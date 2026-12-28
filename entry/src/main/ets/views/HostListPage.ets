// 主机列表页（t6 / M6-6 交付）。路由名 HostList（架构文档 §6）。
// Navigation 的 NavBar 首页内容（不经 NavDestination onReady，NavPathStack 由
// Index @Provide('navStack') 注入）；pageMap 同时注册 HostList 分支保持 §6 字面一致。
// 刷新机制：navBarTick（Index 在 onNavBarStateChange 可见时递增）@Watch 触发
// reload——覆盖子页 pop 返回（含系统返回键）与首次进入。

import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { display } from '@kit.ArkUI';
import { Host, AuthMethod } from '../types/Host';
import { AppError } from '../core/errors/AppError';
import { sessionManager, ConnectOptions } from '../core/ssh/SessionManager';
import { Session } from '../core/ssh/Session';
import { HostKeyDecision, HostKeyPromptInfo } from '../core/ssh/HostKeyVerifier';
import { TerminalTheme } from '../components/terminal/TerminalTheme';
import { appServices, AppServices } from './AppServices';
import { FingerprintDialog, FpDecision, FpVerifyRequest } from '../components/common/FingerprintDialog';

const LOG_DOMAIN: number = 0x0620; // M6 UI 层
const LOG_TAG = 'AiSSH.HostList';

// 连接发起时的 PTY 尺寸估算结果（ArkTS 禁对象字面量类型，显式声明类）。
class TerminalSize {
  cols: number = 80;
  rows: number = 24;
}

// TOFU 弹窗挂起态：request 为呈现数据，resolve 回填连接流程的等待 Promise。
export class FpDialogState {
  request: FpVerifyRequest = new FpVerifyRequest('first', '', 22, '', '');
  resolve: (d: FpDecision) => void = (_d: FpDecision): void => {};
}

@Component
export struct HostListPage {
  @Consume('navStack') pathStack: NavPathStack;
  @Consume('navBarTick') @Watch('onTickChange') navBarTick: number;

  @State private hosts: Host[] = [];
  @State private loading: boolean = true;
  @State private errText: string = '';
  @State private connectingId: string = '';
  @State private fpDialog: FpDialogState | null = null;

  private svc: AppServices | null = null;
  private theme: TerminalTheme = new TerminalTheme();

  aboutToAppear(): void {
    // getContext(this) 已废弃（API 26 警告），用 UIContext.getHostContext。
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      this.svc = appServices(ctx);
    }
    this.reload();
  }

  // navBarTick @Watch 回调：NavBar 重新可见（子页 pop 返回）→ 刷新列表。
  onTickChange(): void {
    this.reload();
  }

  // 进编辑页：注册 onPop —— 编辑页保存路径 pop(true) 触发精确刷新；
  // 系统返回键 / 取消路径由 navBarTick 兜底（双保险，刷新幂等）。
  private pushEditHost(): void {
    this.pathStack.pushPathByName('EditHost', '', (popInfo: PopInfo): void => {
      this.reload();
    });
  }

  private async reload(): Promise<void> {
    const svc = this.svc;
    if (svc === null) {
      return;
    }
    this.loading = true;
    this.errText = '';
    try {
      this.hosts = await svc.hostRepo.list();
    } catch (e) {
      // 列表加载失败必须可见（HostRepository 对单条坏数据已做跳过，这里只剩
      // preferences 打不开等环境级故障）。
      this.errText = '主机列表加载失败：' + (e as Error).message;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'load hosts failed: %{public}s', (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  // ---- 连接（SessionManager 全流程：connect → TOFU → auth → openShell）----
  // markConnected 由 SessionManager.connect 内部完成（UI 不重复调）；
  // 失败一律 AppError（§8），UI 只呈现 summarize()。
  private async connectHost(host: Host): Promise<void> {
    // 复用优先：该主机已有存活会话（终端页"保持后台"留下的）→ 直接回到终端页
    // 激活它，不重复新建连接（与终端页"退出时询问是否关闭"的语义配套）。
    // shellChannelId >= 0 排除连接中间态（shell 未开）与收尾中的会话。
    const existing = sessionManager.list().find(
      (s: Session): boolean => s.host.id === host.id && s.shellChannelId >= 0);
    if (existing !== undefined) {
      this.pathStack.pushPathByName('TerminalTabs', existing.nativeId);
      return;
    }
    if (this.connectingId !== '') {
      return;
    }
    this.connectingId = host.id;
    this.errText = '';
    try {
      const opts = new ConnectOptions();
      const size = this.estimateTerminalSize();
      opts.cols = size.cols;
      opts.rows = size.rows;
      // per-call TOFU 回调（t3 对齐接口）：本页 FingerprintDialog 的挂起决议
      // 直接进连接流程，优先于 init() 的全局兜底（default reject）。
      opts.verifyHostKey = (info: HostKeyPromptInfo): Promise<HostKeyDecision> => {
        return this.promptHostKey(info);
      };
      const session = await sessionManager.connect(host, opts);
      // 推入终端页：param = native sessionId（TerminalTabs 据此选活动 tab）。
      this.pathStack.pushPathByName('TerminalTabs', session.nativeId);
    } catch (e) {
      const err = e instanceof AppError ? e
        : AppError.parseNativeReject((e as Error).message);
      this.errText = err.summarize();
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'connect failed: %{public}s', err.summarize());
    } finally {
      this.connectingId = '';
    }
  }

  // TOFU prompt 适配：core 的 HostKeyPromptInfo → FingerprintDialog 的
  // FpVerifyRequest，弹窗决议映射回 HostKeyDecision（accept/replace→ACCEPT，
  // abort→REJECT）。'replace' 仅在变更态且 alias 二确匹配后可能出现。
  private async promptHostKey(info: HostKeyPromptInfo): Promise<HostKeyDecision> {
    const req = new FpVerifyRequest(
      info.firstSeen ? 'first' : 'changed',
      info.host, info.port, info.keyType, info.sha256Base64);
    req.oldKeyType = info.oldKeyType;
    req.oldSha256Base64 = info.oldSha256Base64;
    // 变更二确期待输入：alias 优先，空则兜底 host（FingerprintDialog 内部对空串
    // expectAlias 一律不匹配，这里保证非空）。
    req.expectAlias = info.alias !== '' ? info.alias : info.host;
    const d = await this.confirmHostKey(req);
    return (d === 'accept' || d === 'replace') ? HostKeyDecision.ACCEPT
      : HostKeyDecision.REJECT;
  }

  // 连接发起时的 PTY 尺寸估算：按窗口尺寸 - TerminalTabs 固定 chrome
  // （tab 条 + 修饰键三行 + 内边距）粗算。TerminalTabs 进入后的 onAreaChange
  // 会得到精确值；M6 不做运行时 resize（Session.resizePty 已备，M7 接）。
  private estimateTerminalSize(): TerminalSize {
    const size = new TerminalSize();
    try {
      const d = display.getDefaultDisplaySync();
      // 全局 px2vp 已废弃（API 26 警告），用 UIContext.px2vp。
      const ui = this.getUIContext();
      const wVp = ui.px2vp(d.width);
      const hVp = ui.px2vp(d.height);
      // chrome：tab 条 36 + 修饰键三行约 102 + TerminalView 内边距 4。
      const chromeH = 36 + 102 + 4;
      size.cols = Math.max(40, Math.floor((wVp - 4) / this.theme.cellWidth));
      size.rows = Math.max(8, Math.floor((hVp - chromeH) / this.theme.cellHeight));
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'display size unavailable: %{public}s',
        (e as Error).message);
      // 估算失败保持默认 80x24。
    }
    return size;
  }

  // TOFU 决策等待：把弹窗的用户选择回填给连接流程的 await 点。
  // T3 的 HostKeyVerifier 通过该回调拿到 first/changed 事实与本页弹窗交互。
  private confirmHostKey(req: FpVerifyRequest): Promise<FpDecision> {
    return new Promise<FpDecision>((resolve) => {
      const state = new FpDialogState();
      state.request = req;
      state.resolve = resolve;
      this.fpDialog = state;
    });
  }

  private onFpDecide(d: FpDecision): void {
    const cur = this.fpDialog;
    if (cur !== null) {
      this.fpDialog = null;
      cur.resolve(d);
    }
  }

  // ---- 删除（长按触发）----
  private confirmRemove(host: Host): void {
    const name = host.alias !== '' ? host.alias : (host.host + ':' + host.port.toString());
    // AlertDialog.show 已废弃（API 26 警告），用 UIContext.showAlertDialog。
    this.getUIContext().showAlertDialog({
      title: '删除主机',
      message: '删除 "' + name + '"？保存的密码与已信任指纹将一并清除。',
      autoCancel: true,
      primaryButton: {
        value: '取消',
        action: (): void => {}
      },
      secondaryButton: {
        value: '删除',
        fontColor: $r('app.color.danger'),
        action: (): void => { this.removeHost(host); }
      }
    });
  }

  private async removeHost(host: Host): Promise<void> {
    const svc = this.svc;
    if (svc === null) {
      return;
    }
    try {
      // 主数据先删：档案删除成功即达成用户目标；密码/指纹清理为尽力而为联动。
      await svc.hostRepo.remove(host.id);
    } catch (e) {
      this.errText = '删除失败：' + (e as Error).message;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'remove host failed: %{public}s', (e as Error).message);
      return;
    }
    try {
      await svc.vault.removePassword(host.id);
    } catch (e) {
      // hostId 已无引用，残留密码无安全影响；记录而非中断。
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'password cleanup failed (ignored): %{public}s',
        (e as Error).message);
    }
    try {
      await svc.knownHosts.remove(host.host, host.port);
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'knownhost cleanup failed (ignored): %{public}s',
        (e as Error).message);
    }
    this.reload();
  }

  // ---- 展示辅助 ----

  private displayName(host: Host): string {
    return host.alias !== '' ? host.alias : (host.host + ':' + host.port.toString());
  }

  private authBadge(m: AuthMethod): string {
    return m === 'publickey' ? '密钥' : '密码';
  }

  private relativeTime(ts: number): string {
    if (ts <= 0) {
      return '从未连接';
    }
    const diff = Date.now() - ts;
    const minute = 60 * 1000;
    const hour = 60 * minute;
    const day = 24 * hour;
    if (diff < minute) {
      return '刚刚';
    }
    if (diff < hour) {
      return Math.floor(diff / minute).toString() + ' 分钟前';
    }
    if (diff < day) {
      return Math.floor(diff / hour).toString() + ' 小时前';
    }
    if (diff < 7 * day) {
      return Math.floor(diff / day).toString() + ' 天前';
    }
    const d = new Date(ts);
    return d.getFullYear().toString() + '-' + (d.getMonth() + 1).toString()
      + '-' + d.getDate().toString();
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Column() {
        // ---- 自绘 header（NavBar 形态下 Navigation 标题栏隐藏）----
        Row() {
          Text('AiSSH')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Button('密钥')
            .fontSize(13)
            .height(32)
            .padding({ left: 12, right: 12 })
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(16)
            .margin({ right: 8 })
            .onClick((): void => { this.pathStack.pushPathByName('KeyManager', ''); })
          Button('设置')
            .fontSize(13)
            .height(32)
            .padding({ left: 12, right: 12 })
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(16)
            .onClick((): void => { this.pathStack.pushPathByName('Settings', ''); })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 10, bottom: 10 })

        if (this.errText !== '') {
          Text(this.errText)
            .fontSize(12)
            .fontColor($r('app.color.danger'))
            .width('100%')
            .padding({ left: 16, right: 16 })
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        // ---- 列表 / 空态 ----
        if (this.loading) {
          Column({ space: 8 }) {
            LoadingProgress().width(28).height(28).color($r('app.color.accent'))
            Text('加载中…')
              .fontSize(13)
              .fontColor($r('app.color.text_tertiary'))
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.hosts.length === 0) {
          Column({ space: 12 }) {
            Text('❯')
              .fontSize(44)
              .fontColor($r('app.color.empty_icon'))
            Text('还没有主机')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Text('添加第一台主机，开始使用 SSH 终端')
              .fontSize(13)
              .fontColor($r('app.color.text_tertiary'))
            Button('添加主机')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.on_accent'))
              .backgroundColor($r('app.color.accent'))
              .height(40)
              .padding({ left: 24, right: 24 })
              .borderRadius(20)
              .margin({ top: 8 })
              .onClick((): void => { this.pushEditHost(); })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          // 中间滚动区（min-height:0 由 layoutWeight + List 自身约束保证）
          List({ space: 10 }) {
            Repeat<Host>(this.hosts).each((row: RepeatItem<Host>) => {
              ListItem() {
                Row({ space: 12 }) {
                  Column({ space: 3 }) {
                    Text(this.displayName(row.item))
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(row.item.user + '@' + row.item.host + ':' + row.item.port.toString())
                      .fontSize(12)
                      .fontColor($r('app.color.text_secondary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  Column({ space: 4 }) {
                    Text(this.authBadge(row.item.authMethod))
                      .fontSize(10)
                      .fontColor($r('app.color.accent'))
                      .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                      .borderRadius(8)
                      .backgroundColor($r('app.color.tab_active_bg'))
                    Text(this.connectingId === row.item.id ? '连接中…' : this.relativeTime(row.item.lastConnectedAt))
                      .fontSize(11)
                      .fontColor($r('app.color.text_tertiary'))
                  }
                  .alignItems(HorizontalAlign.End)
                }
                .width('100%')
                .padding(14)
                .borderRadius(12)
                .backgroundColor($r('app.color.card_bg'))
                .onClick((): void => { this.connectHost(row.item); })
                .gesture(LongPressGesture()
                  .onAction((): void => { this.confirmRemove(row.item); }))
              }
            })
              .key((host: Host): string => host.id)
              .virtualScroll()
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 16, right: 16, top: 4, bottom: 88 })
          .scrollBar(BarState.Auto)
          .edgeEffect(EdgeEffect.Spring)
        }
      }
      .width('100%')
      .height('100%')

      // ---- FAB：添加主机 ----
      if (this.hosts.length > 0) {
        Button('+')
          .fontSize(24)
          .fontColor($r('app.color.on_accent'))
          .backgroundColor($r('app.color.accent'))
          .width(52)
          .height(52)
          .borderRadius(26)
          .shadow({ radius: 8, color: '#33000000', offsetY: 4 })
          .margin(20)
          .onClick((): void => { this.pushEditHost(); })
      }

      // ---- TOFU 指纹弹窗（连接流程挂起时呈现）----
      if (this.fpDialog !== null) {
        FingerprintDialog({
          request: this.fpDialog.request,
          onDecide: (d: FpDecision): void => { this.onFpDecide(d); },
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_bg'))
  }
}
