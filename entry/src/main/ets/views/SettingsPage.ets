// 设置页（t6 / M6-6 交付）。路由名 Settings（架构文档 §6）。
// 承载 M1-M4 调试宿主（pages/Index.ets 旧版）的探针表单：Ping / TCP Echo /
// Connect→exec 三条一次性调试路径原样迁移（CLAUDE.md：调试按钮保留到调试页，
// 功能不丢）。Open Shell 调试路径由 M6 正式流（主机列表→连接→终端标签页）完整
// 承接，不再单独保留按钮。
// 网络调用一律经 core/napi/NativeSsh re-export（全仓唯一 import libsshnapi.so
// 的文件），UI 层不开新口子。

import nativeSsh from '../core/napi/NativeSsh';
import { util } from '@kit.ArkTS';
import { AppError } from '../core/errors/AppError';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppSettings, RendererKind, RENDERER_CANVAS, RENDERER_TEXT } from '../storage/AppSettings';

const LOG_DOMAIN: number = 0x0620; // M6 UI 层
const LOG_TAG = 'AiSSH.Settings';

@Component
export struct SettingsPage {
  // ---- 调试表单状态（自旧 Index.ets 原样迁移，默认值不动）----
  @State host: string = '47.99.139.104';
  @State port: string = '22';
  @State user: string = 'username';
  @State password: string = '';
  @State cmd: string = 'uname -a';
  @State result: string = 'Fill host / port / user / password, then choose an action.';
  @State busy: boolean = false;

  // ---- 渲染引擎选择（终端页按此值选择渲染组件，重进终端页生效）----
  @State renderer: RendererKind = 'text';
  private settings: AppSettings | null = null;

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      this.settings = new AppSettings(ctx);
      this.settings.getRenderer().then((k: RendererKind): void => {
        this.renderer = k;
      }).catch((_e: Error): void => {
      });
    }
  }

  private async pickRenderer(k: RendererKind): Promise<void> {
    this.renderer = k;
    const s = this.settings;
    if (s === null) {
      return;
    }
    try {
      await s.setRenderer(k);
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'set renderer failed: %{public}s',
        (e as Error).message);
    }
  }

  private parsePort(): number {
    const p = parseInt(this.port);
    return Number.isNaN(p) ? 22 : p;
  }

  private runPing(): void {
    try {
      this.result = nativeSsh.pingNative('hi');
    } catch (e) {
      this.result = 'ping ERROR: ' + (e as Error).message;
    }
  }

  private async runTcpEcho(): Promise<void> {
    this.busy = true;
    this.result = 'tcpEcho: connecting tcpbin.com:4242 …';
    try {
      const encoder: util.TextEncoder = new util.TextEncoder();
      const payload: Uint8Array = encoder.encodeInto('hello aissh\n');
      const respBuf: ArrayBuffer =
        await nativeSsh.tcpEcho('tcpbin.com', 4242, payload.buffer as ArrayBuffer);
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
      const echoed: string = decoder.decodeToString(new Uint8Array(respBuf));
      this.result = 'tcpEcho OK (' + respBuf.byteLength + 'B): ' + echoed.trim();
    } catch (e) {
      this.result = 'tcpEcho ERROR: ' + (e as Error).message;
    } finally {
      this.busy = false;
    }
  }

  private async runSshExec(): Promise<void> {
    this.busy = true;
    let sessionId: number = -1;
    try {
      this.result = 'connecting ' + this.host + ':' + this.port + ' …';
      const conn = await nativeSsh.sshConnect(this.host, this.parsePort());
      sessionId = conn.session;
      this.result = 'host key ' + conn.hostKey.type + ' ' + conn.hostKey.sha256Base64
        + '\nauthenticating …';
      await nativeSsh.sshAuthPassword(sessionId, this.user, this.password);
      this.result = 'auth OK — exec: ' + this.cmd;
      const exec = await nativeSsh.sshExec(sessionId, this.cmd);
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
      const text: string = decoder.decodeToString(new Uint8Array(exec.output));
      this.result = '[exit ' + exec.exitCode + ']\n' + text
        + '\n--- host key: ' + conn.hostKey.type + ' ' + conn.hostKey.sha256Base64;
    } catch (e) {
      // 错误折射（架构 §8：UI 只见 AppError）：native reject 字符串 → AppError
      const appErr = e instanceof AppError ? e : AppError.parseNativeReject((e as Error).message);
      this.result = 'SSH ERROR: ' + appErr.summarize();
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'debug exec failed: %{public}s', appErr.summarize());
    } finally {
      if (sessionId >= 0) {
        try {
          await nativeSsh.sshDisconnect(sessionId);
        } catch (_) {
          // 调试路径：断开清理失败无处置价值，保留原静默行为（自旧 Index.ets 迁移）。
        }
      }
      this.busy = false;
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: 12 }) {
          // ---- 终端渲染引擎 ----
          Text('终端渲染引擎')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .width('100%')

          Column({ space: 10 }) {
            Row({ space: 8 }) {
              Button('文本（默认）')
                .fontSize(13)
                .height(34)
                .layoutWeight(1)
                .fontColor(this.renderer === RENDERER_TEXT
                  ? $r('app.color.on_accent') : $r('app.color.text_secondary'))
                .backgroundColor(this.renderer === RENDERER_TEXT
                  ? $r('app.color.accent') : $r('app.color.card_bg'))
                .onClick((): void => { this.pickRenderer(RENDERER_TEXT); })
              Button('画布（实验）')
                .fontSize(13)
                .height(34)
                .layoutWeight(1)
                .fontColor(this.renderer === RENDERER_CANVAS
                  ? $r('app.color.on_accent') : $r('app.color.text_secondary'))
                .backgroundColor(this.renderer === RENDERER_CANVAS
                  ? $r('app.color.accent') : $r('app.color.card_bg'))
                .onClick((): void => { this.pickRenderer(RENDERER_CANVAS); })
            }
            .width('100%')

            Text('画布引擎用离线字形图集绘制（英文/符号为 CascadiaMono），' +
              '大流量输出更稳；中文等图集外字符回退系统字体。切换后重新进入终端会话生效。')
              .fontSize(12)
              .fontColor($r('app.color.text_tertiary'))
              .lineHeight(17)
              .width('100%')
          }
          .width('100%')
          .padding(14)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_bg'))

          // ---- 调试探针（M1-M4 迁移）----
          Text('调试探针')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .width('100%')

          Column({ space: 10 }) {
            TextInput({ placeholder: 'host', text: this.host })
              .onChange((v: string): void => { this.host = v; })
            TextInput({ placeholder: 'port', text: this.port })
              .type(InputType.Number)
              .onChange((v: string): void => { this.port = v; })
            TextInput({ placeholder: 'username', text: this.user })
              .onChange((v: string): void => { this.user = v; })
            TextInput({ placeholder: 'password', text: this.password })
              .type(InputType.Password)
              .onChange((v: string): void => { this.password = v; })
            TextInput({ placeholder: 'exec command', text: this.cmd })
              .onChange((v: string): void => { this.cmd = v; })

            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
              Button('Ping').margin(4).onClick((): void => { this.runPing(); }).enabled(!this.busy)
              Button('TCP Echo').margin(4).onClick((): void => { this.runTcpEcho(); }).enabled(!this.busy)
              Button('Connect → exec').margin(4).onClick((): void => { this.runSshExec(); }).enabled(!this.busy)
            }
            .width('100%')

            Text(this.result)
              .fontSize(13)
              .width('100%')
              .padding(10)
              .backgroundColor($r('app.color.result_bg'))
              .fontColor($r('app.color.text_primary'))
              .borderRadius(6)
          }
          .width('100%')
          .padding(14)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_bg'))

          // ---- 说明 ----
          Text('说明：探针直连输入的主机，不写入主机列表；exec 结果为一次性拉取。'
            + '交互式 shell 请回到主机列表连接正式会话。')
            .fontSize(12)
            .fontColor($r('app.color.text_tertiary'))
            .lineHeight(17)
            .width('100%')
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 24 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
    }
    .title('设置')
    .backgroundColor($r('app.color.page_bg'))
  }
}
