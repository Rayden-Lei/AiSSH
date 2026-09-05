// 单个 SSH 会话的 ArkTS 侧视图（架构文档 §3）。
// t3（M6-3）交付。包装 native 句柄 + 主机元数据 + 事件回调；
// 状态迁移一律经 SessionStateMachine 纯函数，本类只做"记录 + 通知"，不藏策略。
// 回调由 UI/ViewModel 注入（零 ArkUI import），事件流：
//   native 全局事件 → SessionManager 按 sessionId 分发 → Session.handleNativeEvent
//   → 状态机迁移 + channels 维护 + callbacks 触发。

import { hilog } from '@kit.PerformanceAnalysisKit';
import nativeSsh from '../napi/NativeSsh';
import { Host } from '../../types/Host';
import {
  NativeSshEvent, isChannelData, isChannelEof, isChannelClosed, isSessionError
} from '../../types/SessionEvents';
import { AppError, ErrorOrigin } from '../errors/AppError';
import { ErrorCode } from '../errors/ErrorCode';
import { SessionState, SessionEvent, transition } from './SessionStateMachine';

const LOG_DOMAIN: number = 0x0620; // M6 会话层
const LOG_TAG = 'AiSSH.Session';

// 通道数据回放缓冲条目（ArkTS 禁对象字面量类型，显式具名类）。
class BufferedChannelData {
  channelId: number = -1;
  data: ArrayBuffer = new ArrayBuffer(0);
  constructor(channelId: number, data: ArrayBuffer) {
    this.channelId = channelId;
    this.data = data;
  }
}

// 会话级回调集合（全部可选；由 ViewModel/UI 注入）。
// onChannelXxx 携带 channelId，为 M7 多通道（exec + shell 并存）预留。
export class SessionCallbacks {
  onStateChanged?: (from: SessionState, to: SessionState) => void;
  onChannelData?: (channelId: number, data: ArrayBuffer) => void;
  onChannelEof?: (channelId: number) => void;
  onChannelClosed?: (channelId: number, exitCode: number) => void;
  onSessionError?: (error: AppError) => void;
}

export class Session {
  readonly host: Host;              // 连接时的主机档案快照（后续编辑不影响在连会话）
  nativeId: number = -1;            // native 句柄，sshConnect 成功后由 manager 填入
  state: SessionState = SessionState.Idle;
  connectedAt: number = 0;          // 连接成功时刻（epoch ms）
  shellChannelId: number = -1;      // 当前 shell 通道；-1 = 未开（M6 单 shell）
  channels: number[] = [];          // 活跃通道 id 列表（M7 多通道用）
  lastError?: AppError;             // 最近一次会话级错误（UI 展示用）
  callbacks: SessionCallbacks = new SessionCallbacks();

  // 通道数据回放缓冲：消费者（TerminalView）挂接 onChannelData 前到达的数据
  // （shell banner + 首个提示符是典型）先存这里，挂接后 drain 回放——否则
  // openShell 到页面挂接的窗口期输出全部丢失，终端黑屏直到用户按键。
  private pendingData: BufferedChannelData[] = [];
  private pendingBytes: number = 0;
  // 回放缓冲上限：超过丢最旧（保持后台期间的大流量输出不会撑爆内存）。
  private static readonly PENDING_CAP_BYTES: number = 256 * 1024;

  constructor(host: Host) {
    this.host = host;
  }

  // 派发状态机事件：纯函数迁移 + 变化通知。任何组件都不直接改 state。
  dispatch(event: SessionEvent): void {
    const from = this.state;
    const to = transition(from, event);
    if (to !== from) {
      this.state = to;
      if (this.callbacks.onStateChanged !== undefined) {
        this.callbacks.onStateChanged(from, to);
      }
    }
  }

  // 消费一条经 SessionManager 按 sessionId 分发来的 native 事件。
  // 未知 kind（如 t4 新增的 'sign'）在此 warn 并忽略——签名桥由 M6-5 的
  // signer 包装走独立路径，不经会话分发。
  handleNativeEvent(e: NativeSshEvent): void {
    const channelId = e.channelId ?? -1;
    if (isChannelData(e)) {
      const data = e.data ?? new ArrayBuffer(0);
      this.dispatch(SessionEvent.ChannelData);
      if (this.callbacks.onChannelData !== undefined) {
        this.callbacks.onChannelData(channelId, data);
      } else {
        // 消费者未挂接：缓冲等待回放，不能丢（否则首屏无提示符）。
        this.bufferChannelData(channelId, data);
      }
      return;
    }
    if (isChannelEof(e)) {
      this.dispatch(SessionEvent.ChannelEof);
      if (this.callbacks.onChannelEof !== undefined) {
        this.callbacks.onChannelEof(channelId);
      }
      return;
    }
    if (isChannelClosed(e)) {
      this.removeChannel(channelId);
      this.dispatch(SessionEvent.ChannelClosed);
      if (this.callbacks.onChannelClosed !== undefined) {
        this.callbacks.onChannelClosed(channelId, e.exitCode ?? -1);
      }
      return;
    }
    if (isSessionError(e)) {
      // errorCode=0 表示 native 未提供码值（M4 现状），按 message 折射。
      const err: AppError = (e.errorCode ?? 0) !== 0
        ? AppError.fromLibssh2(e.errorCode as number, e.message)
        : AppError.parseNativeReject(e.message ?? 'native session error');
      this.lastError = err;
      this.dispatch(SessionEvent.SessionError);
      if (this.callbacks.onSessionError !== undefined) {
        this.callbacks.onSessionError(err);
      }
      return;
    }
    hilog.warn(LOG_DOMAIN, LOG_TAG,
      'session %{public}d ignore native event kind %{public}s', e.sessionId, e.kind);
  }

  // ---- 便捷操作（薄封装，错误不吞：AppError 折射后原样上抛）----

  // 向当前 shell 写入字节（键盘输入 / 粘贴）。
  async write(data: ArrayBuffer): Promise<number> {
    this.assertShell();
    try {
      return await nativeSsh.sshChannelWrite(this.nativeId, this.shellChannelId, data);
    } catch (e) {
      throw AppError.parseNativeReject(e instanceof Error ? e.message : String(e));
    }
  }

  // 终端尺寸变化时同步 PTY。
  async resizePty(cols: number, rows: number): Promise<void> {
    this.assertShell();
    try {
      await nativeSsh.sshResizePty(this.nativeId, this.shellChannelId, cols, rows);
    } catch (e) {
      throw AppError.parseNativeReject(e instanceof Error ? e.message : String(e));
    }
  }

  // 消费者挂接后调用：按到达顺序回放缓冲中的通道数据，此后数据实时直达。
  // onChannelData 未挂接时不回放（等下次挂接再 drain）。
  drainPendingChannelData(): void {
    const cb = this.callbacks.onChannelData;
    if (cb === undefined || this.pendingData.length === 0) {
      return;
    }
    const pend = this.pendingData;
    this.pendingData = [];
    this.pendingBytes = 0;
    for (const p of pend) {
      cb(p.channelId, p.data);
    }
  }

  // ---- 内部 ----

  private bufferChannelData(channelId: number, data: ArrayBuffer): void {
    this.pendingData.push(new BufferedChannelData(channelId, data));
    this.pendingBytes += data.byteLength;
    while (this.pendingBytes > Session.PENDING_CAP_BYTES && this.pendingData.length > 1) {
      const drop = this.pendingData.shift();
      if (drop === undefined) {
        break;
      }
      this.pendingBytes -= drop.data.byteLength;
    }
  }

  private assertShell(): void {
    if (this.state !== SessionState.Ready || this.shellChannelId < 0) {
      throw new AppError(ErrorCode.SSH_CHANNEL_CLOSED, ErrorOrigin.APP,
        '会话不可用（state=' + this.state + ' shell=' + this.shellChannelId + '）');
    }
  }

  private removeChannel(channelId: number): void {
    this.channels = this.channels.filter((c: number): boolean => c !== channelId);
    if (this.shellChannelId === channelId) {
      this.shellChannelId = -1;
    }
  }
}
