// 终端标签页（t6 / M6-6 交付）。路由名 TerminalTabs（架构文档 §6）。
// 多会话标签容器：自绘 tab 条（Tabs 组件的 tab 样式定制受限）+ Stack 叠放所有
// TerminalView，以 visibility 切换显隐——切走再切回不销毁组件，ScreenBuffer /
// VT 解析状态 / 事件监听全保留（TerminalView 内部自持 listener 与解析链）。
// cols/rows 不写死：onAreaChange 拿内容区实际宽高，按 TerminalTheme 字号粗算
// （cellWidth/cellHeight），首帧算好再挂 TerminalView（其 cols/rows 为构造时
// 一次性入参，M6 不做运行时 resize）。
// 会话数据源：T3 SessionManager 接入后由 HostList 连接流 push 进入本页并填充
// sessions；当前为骨架（结构+渲染完整，数据接入点见 TODO(t3)）。

import { hilog } from '@kit.PerformanceAnalysisKit';
import { TerminalView } from '../components/terminal/TerminalView';
import { TerminalTheme } from '../components/terminal/TerminalTheme';
import { sessionManager } from '../core/ssh/SessionManager';
import { Session } from '../core/ssh/Session';

const LOG_DOMAIN: number = 0x0620; // M6 UI 层
const LOG_TAG = 'AiSSH.TerminalTabs';

// 一个标签页对应的 shell 会话。sessionId/channelId 对接 native 句柄，
// title 为 tab 条显示名（host alias 或 user@host:port）。
export class TabSession {
  sessionId: number = -1;
  channelId: number = -1;
  title: string = '';
  hostId: string = '';

  constructor(sessionId: number, channelId: number, title: string, hostId: string) {
    this.sessionId = sessionId;
    this.channelId = channelId;
    this.title = title;
    this.hostId = hostId;
  }
}

@Component
export struct TerminalTabsPage {
  private pathStack: NavPathStack | null = null;
  private theme: TerminalTheme = new TerminalTheme();

  @State private sessions: TabSession[] = [];
  @State private activeSessionId: number = -1;
  @State private cols: number = 0; // 内容区首帧测量后填充
  @State private rows: number = 0;
  // 主动退出流程中（closeAllAndExit）：抑制 onChannelClosed 的自动 pop，防双 pop。
  private exiting: boolean = false;

  build() {
    NavDestination() {
      Column() {
        // ---- 自绘 tab 条 ----
        Scroll() {
          Row({ space: 4 }) {
            ForEach(this.sessions, (s: TabSession) => {
              Row({ space: 6 }) {
                Text(s.title)
                  .fontSize(12)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .fontColor(this.activeSessionId === s.sessionId
                    ? $r('app.color.text_primary') : $r('app.color.text_tertiary'))
                  .constraintSize({ maxWidth: 120 })
                Text('×')
                  .fontSize(14)
                  .fontColor($r('app.color.text_tertiary'))
                  .onClick((): void => { this.closeTab(s); })
              }
              .padding({ left: 12, right: 10, top: 6, bottom: 6 })
              .borderRadius(8)
              .backgroundColor(this.activeSessionId === s.sessionId
                ? $r('app.color.tab_active_bg') : Color.Transparent)
              .onClick((): void => { this.activeSessionId = s.sessionId; })
            }, (s: TabSession): string => s.sessionId.toString())
          }
          .padding({ left: 8, right: 8 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .height(36)
        .backgroundColor($r('app.color.tab_bar_bg'))

        // ---- 内容区：所有会话叠放，visibility 切换（保内容不销毁）----
        Stack() {
          if (this.cols > 0 && this.rows > 0) {
            ForEach(this.sessions, (s: TabSession) => {
              TerminalView({
                sessionId: s.sessionId,
                channelId: s.channelId,
                cols: this.cols,
                rows: this.rows,
                onClosed: (): void => { this.onChannelClosed(s); },
              })
                .width('100%')
                .height('100%')
                .visibility(this.activeSessionId === s.sessionId
                  ? Visibility.Visible : Visibility.None)
            }, (s: TabSession): string => 'term-' + s.sessionId.toString())
          } else {
            // 首帧测量中
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#0c0c0c')
          }
        }
        .width('100%')
        .layoutWeight(1)
        .alignContent(Alignment.TopStart)
        .backgroundColor('#0c0c0c')
        .onAreaChange((_oldValue: Area, newValue: Area): void => {
          // 动态尺寸（队长裁决）：按容器宽高与字号粗算 cols/rows，不写死 80x24。
          const w = typeof newValue.width === 'number' ? newValue.width : 0;
          const h = typeof newValue.height === 'number' ? newValue.height : 0;
          if (w > 0 && h > 0) {
            const usableW = Math.max(0, w - 2 * this.theme.padding);
            const usableH = Math.max(0, h - 2 * this.theme.padding);
            const cols = Math.floor(usableW / this.theme.cellWidth);
            const rows = Math.floor(usableH / this.theme.cellHeight);
            // 下限保护：过小容器（折叠分屏）退化为 40x8，避免 0/负数进 ScreenBuffer。
            this.cols = Math.max(40, cols);
            this.rows = Math.max(8, rows);
          }
        })
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true) // 终端页沉浸：tab 条即标题区，深色固定
    .backgroundColor('#0c0c0c')
    // 返回拦截（手势/返回键）：弹窗决议"关闭会话"或"保持后台"。保持后台后
    // 会话留在 SessionManager，主机列表点击同主机直接回到本页（不重连）。
    .onBackPressed((): boolean => {
      if (this.exiting) {
        return true; // 关闭流程进行中，忽略再次返回
      }
      this.confirmExit();
      return true; // 一律拦截默认返回，由弹窗决议
    })
    .onReady((context: NavDestinationContext) => {
      this.pathStack = context.pathStack;
      // param = 初始会话的 native sessionId（HostList connect 成功后 push）。
      const p = context.pathInfo.param as number | undefined;
      const preferId = p !== undefined ? p : -1;
      this.refreshSessions(preferId);
    })
  }

  // 从 sessionManager 拉全部活跃 shell 会话渲染 tabs。
  // preferId：进入本页时希望激活的会话（无 / 已失效时取第一个）。
  private refreshSessions(preferId: number): void {
    const active = sessionManager.list();
    const tabs: TabSession[] = [];
    for (const s of active) {
      if (s.shellChannelId < 0) {
        continue; // 无 shell 通道的会话（异常收尾中）不进 tab
      }
      tabs.push(new TabSession(s.nativeId, s.shellChannelId, this.sessionTitle(s), s.host.id));
    }
    this.sessions = tabs;
    let next = preferId;
    let found = false;
    for (const t of tabs) {
      if (t.sessionId === preferId) {
        found = true;
        break;
      }
    }
    if (!found) {
      next = tabs.length > 0 ? tabs[0].sessionId : -1;
    }
    this.activeSessionId = next;
  }

  private sessionTitle(s: Session): string {
    const h = s.host;
    if (h.alias !== '') {
      return h.alias;
    }
    return h.user + '@' + h.host + ':' + h.port.toString();
  }

  // channel 关闭（对端 eof/closed 或断网）→ 移除 tab；全关自动 pop 回列表。
  private onChannelClosed(s: TabSession): void {
    const before = this.sessions.length;
    this.sessions = this.sessions.filter((t: TabSession): boolean => t.sessionId !== s.sessionId);
    if (this.sessions.length === before) {
      return;
    }
    if (this.activeSessionId === s.sessionId) {
      this.activeSessionId = this.sessions.length > 0 ? this.sessions[0].sessionId : -1;
    }
    if (this.sessions.length === 0 && !this.exiting) {
      this.pathStack?.pop();
    }
  }

  // 用户点 × 主动断开：走 sessionManager.disconnect（closeShell+disconnect 收尾，
  // SessionManager 移除登记）。sshDisconnect 销毁会话后 closed 事件不再下发，
  // 本地立即移除 tab；onChannelClosed 幂等（filter 后无变化即返回）。
  private async closeTab(s: TabSession): Promise<void> {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'close tab session=%{public}d', s.sessionId);
    try {
      await sessionManager.disconnect(s.sessionId);
    } catch (e) {
      // 断开失败也要移除 tab（用户意图明确），错误留日志。
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'disconnect failed: %{public}s',
        (e as Error).message);
    }
    this.onChannelClosed(s);
  }

  // 返回拦截的弹窗：让用户选"保持后台"或"关闭会话"；取消（遮罩/返回键）留在终端页。
  private confirmExit(): void {
    if (this.sessions.length === 0) {
      this.pathStack?.pop();
      return;
    }
    // AlertDialog.show 已废弃（API 26 警告），用 UIContext.showAlertDialog。
    this.getUIContext().showAlertDialog({
      title: '退出终端',
      message: '是否关闭 SSH 会话？选择保持后台可从主机列表再次进入继续使用。',
      autoCancel: true,
      primaryButton: {
        value: '保持后台',
        action: (): void => { this.pathStack?.pop(); }
      },
      secondaryButton: {
        value: '关闭会话',
        fontColor: $r('app.color.danger'),
        action: (): void => { this.closeAllAndExit(); }
      }
    });
  }

  // 关闭本页全部会话后返回列表。exiting 抑制 onChannelClosed 的自动 pop：
  // disconnect 后 closed 事件可能异步到达，避免 pop 两次把列表页也带掉。
  private async closeAllAndExit(): Promise<void> {
    this.exiting = true;
    const tabs = this.sessions;
    this.sessions = []; // 本地先清 tab（closed 事件不再下发时也要移除）
    for (const t of tabs) {
      try {
        await sessionManager.disconnect(t.sessionId);
      } catch (e) {
        // 关闭失败也要退出（用户意图明确），错误留日志。
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'exit disconnect failed: %{public}s',
          (e as Error).message);
      }
    }
    this.exiting = false;
    this.pathStack?.pop();
  }
}
