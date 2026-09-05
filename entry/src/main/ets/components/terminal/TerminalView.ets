import nativeSsh from '../../core/napi/NativeSsh';
import { sessionManager } from '../../core/ssh/SessionManager';
import { Session } from '../../core/ssh/Session';
import { ScreenBuffer } from '../../core/terminal/ScreenBuffer';
import { VtParser } from '../../core/terminal/VtParser';
import { VtDispatcher, DispatcherIO } from '../../core/terminal/VtDispatcher';
import { ENTER, BACKSPACE, utf8Encode } from '../../core/terminal/KeyMap';
import { TerminalTextRenderer } from './TerminalTextRenderer';
import { TerminalInputLayer } from './TerminalInputLayer';
import { TerminalCanvasRenderer } from './TerminalCanvasRenderer';
import { TerminalAtlas } from './TerminalAtlas';
import { AppSettings, RendererKind, RENDERER_CANVAS } from '../../storage/AppSettings';
import { TerminalTheme } from './TerminalTheme';
import { font } from '@kit.ArkUI';

class CallbackIO implements DispatcherIO {
  cb: (bytes: Uint8Array) => void = (_b: Uint8Array): void => {};
  write(bytes: Uint8Array): void { this.cb(bytes); }
}

@Component
export struct TerminalView {
  sessionId: number = -1;
  channelId: number = -1;
  cols: number = 80;
  rows: number = 24;
  onClosed: () => void = (): void => {};

  theme: TerminalTheme = new TerminalTheme();
  // 渲染后端（'text' | 'canvas'）：aboutToAppear 读一次设置，本实例生命周期内不热切
  // （重进终端页生效）。atlas 由单例异步加载，就绪后 tick 触发首绘。
  @State rendererKind: RendererKind = 'text';
  @State atlas: TerminalAtlas | undefined = undefined;
  private io: CallbackIO = new CallbackIO();
  private screenBuffer: ScreenBuffer = new ScreenBuffer(80, 24);
  private dispatcher: VtDispatcher = new VtDispatcher(this.screenBuffer, this.io);
  private parser: VtParser = new VtParser(this.dispatcher);
  private sessionRef: Session | null = null;
  private scroller: Scroller = new Scroller();
  @State tick: number = 0;

  @State private imeBuffer: string = '';
  private imePrevLen: number = 0;

  aboutToAppear() {
    font.registerFont({ familyName: 'CascadiaMono', familySrc: $rawfile('fonts/CascadiaMono-Regular.ttf') });
    font.registerFont({ familyName: 'CascadiaMono-Bold', familySrc: $rawfile('fonts/CascadiaMono-Bold.ttf') });

    // 渲染后端选择 + 图集预载（失败不阻塞：canvas 模式 draw() 对未就绪图集安全跳过）。
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      TerminalAtlas.get(ctx).then((a: TerminalAtlas): void => {
        this.atlas = a;
        this.tick = this.tick + 1;
      }).catch((_e: Error): void => {
      });
      new AppSettings(ctx).getRenderer().then((k: RendererKind): void => {
        this.rendererKind = k;
      }).catch((_e: Error): void => {
      });
    }

    if (this.cols !== this.screenBuffer.cols || this.rows !== this.screenBuffer.rows) {
      this.screenBuffer = new ScreenBuffer(this.cols, this.rows);
      this.dispatcher = new VtDispatcher(this.screenBuffer, this.io);
      this.parser = new VtParser(this.dispatcher);
    }
    this.io.cb = (b: Uint8Array): void => { this.writeToChannel(b); };
    // 事件消费走 Session callbacks（全局事件总线在 connect 阶段已注册，早于
    // openShell）——自注册 native listener 会错过 banner/首提示符（首屏黑屏 bug）。
    const session = sessionManager.get(this.sessionId);
    if (session !== undefined) {
      this.sessionRef = session;
      session.callbacks.onChannelData = (channelId: number, data: ArrayBuffer): void => {
        this.onChannelData(channelId, data);
      };
      session.callbacks.onChannelEof = (_channelId: number): void => { this.onClosed(); };
      session.callbacks.onChannelClosed = (_channelId: number, _exitCode: number): void => {
        this.onClosed();
      };
      // 回放挂接前到达的输出（含保持后台期间的服务器输出）。
      session.drainPendingChannelData();
    }

    setTimeout((): void => {
      this.screenBuffer.markAllDirty();
      this.tick = this.tick + 1;
    }, 200);
  }

  aboutToDisappear() {
    // 摘掉 callbacks（组件销毁）；后续数据回到 Session 缓冲，再次进入时回放
    // ——支撑终端页"保持后台再进入"场景。
    if (this.sessionRef !== null) {
      this.sessionRef.callbacks.onChannelData = undefined;
      this.sessionRef.callbacks.onChannelEof = undefined;
      this.sessionRef.callbacks.onChannelClosed = undefined;
      this.sessionRef = null;
    }
  }

  private onChannelData(channelId: number, data: ArrayBuffer): void {
    if (channelId !== this.channelId) return;
    this.parser.feed(new Uint8Array(data));
    this.tick = this.tick + 1;
    this.scroller.scrollEdge(Edge.Bottom);
  }

  private writeToChannel(bytes: Uint8Array): void {
    if (this.sessionId < 0 || this.channelId < 0) return;
    nativeSsh.sshChannelWrite(this.sessionId, this.channelId, bytes.buffer as ArrayBuffer)
      .catch((_e: Error): void => {});
  }

  private onImeChange(value: string): void {
    const len: number = value.length;
    if (len > this.imePrevLen) {
      const added: string = value.substring(this.imePrevLen);
      // TextArea inserts '\n' on Enter — translate to terminal \r.
      const parts: string[] = added.split('\n');
      for (let i = 0; i < parts.length; i++) {
        if (i > 0) {
          this.writeToChannel(ENTER);
        }
        if (parts[i].length > 0) {
          this.writeToChannel(utf8Encode(parts[i]));
        }
      }
    } else if (len < this.imePrevLen) {
      const count: number = this.imePrevLen - len;
      for (let i = 0; i < count; i++) {
        this.writeToChannel(BACKSPACE);
      }
    }
    this.imePrevLen = len;

    // Prevent unbounded buffer growth.
    if (len > 200) {
      this.imeBuffer = '';
      this.imePrevLen = 0;
    }
  }

  build() {
    Column() {
      // Scrollable terminal area — tap to focus keyboard.
      Scroll(this.scroller) {
        if (this.rendererKind === RENDERER_CANVAS) {
          TerminalCanvasRenderer({
            screenBuffer: this.screenBuffer,
            theme: this.theme,
            atlas: this.atlas,
            tick: this.tick,
          })
        } else {
          TerminalTextRenderer({
            screenBuffer: this.screenBuffer,
            theme: this.theme,
            tick: this.tick,
          })
        }
      }
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring)
      .backgroundColor(this.theme.background)
      .align(Alignment.Top)
      // 键盘弹出/收起使视口高度变化时自动跟底（光标总在最后一行）——否则视口
      // 缩小后光标行留在视口外，表现为"内容被键盘遮挡、要手动上滑才能看到"。
      .onAreaChange((_oldValue: Area, _newValue: Area): void => {
        this.scroller.scrollEdge(Edge.Bottom);
      })
      .onClick((): void => { focusControl.requestFocus('terminalIme'); })

      // Hidden TextArea — keyboard stays open on Enter (unlike TextInput).
      TextArea({ text: $$this.imeBuffer })
        .id('terminalIme')
        .width('100%')
        .height(1)
        .opacity(0)
        .defaultFocus(true)
        // SSH 命令输入禁用 IME 句首/词首自动大写（默认会把首字母转成大写）。
        .autoCapitalizationMode(AutoCapitalizationMode.NONE)
        .onChange((value: string): void => { this.onImeChange(value); })

      // Modifier key bar.
      TerminalInputLayer({
        send: (b: Uint8Array): void => { this.writeToChannel(b); },
        getAppCursorKeys: (): boolean => this.screenBuffer.appCursorKeys,
      })
    }
    .width('100%')
    .height('100%')
  }
}
