// 会话管理中枢（架构文档 §3）：模块级单例，不进 AppStorage
// （Map 装 Session 会触发昂贵的 diff，AppStorage 只适合原子 UI 状态）。
// t3（M6-3）交付。职责：
//   ① 持 Map<nativeSessionId, Session>，是 native 句柄之上的唯一登记处；
//   ② 懒注册全局 addEventListener（单 TSFN 事件总线），按 sessionId 精确分发；
//   ③ connect(host) 串起 connect → TOFU 验证 → 认证 → openShell 全流程；
//   ④ disconnect/dispose 语义齐备：最后一个会话移除时自动 removeEventListener
//      （等价 aboutToDisappear 时的清理钩子，UI 页面销毁调 dispose 即可）。
// M6 认证路径：仅密码。公钥（authMethod='publickey'）留接口位——等 t4 签名桥
// 稳定 + M6-5 KeyStore 落地后，在 auth() 的 publickey 分支接入
// NativeSsh 导出的 signer 形包装（Index.d.ts 已注明不要直接调底层两段式 API）。

import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import nativeSsh, { sshAuthPublicKey } from '../napi/NativeSsh';
import { Host } from '../../types/Host';
import { NativeSshEvent } from '../../types/SessionEvents';
import { HostRepository } from '../../storage/HostRepository';
import { CredentialVault } from '../../storage/CredentialVault';
import { KnownHostsStore } from '../../storage/KnownHostsStore';
import { KeyStore } from '../../storage/KeyStore';
import { AppError, ErrorOrigin } from '../errors/AppError';
import { ErrorCode } from '../errors/ErrorCode';
import { Session } from './Session';
import { SessionState, SessionEvent } from './SessionStateMachine';
import { HostKeyVerifier, HostKeyPromptHandler } from './HostKeyVerifier';

const LOG_DOMAIN: number = 0x0620; // M6 会话层
const LOG_TAG = 'AiSSH.Session';

// sshConnect 返回的主机密钥事实（native HostKeyInfo 的 ArkTS 视图）。
// ArkTS 禁止对象字面量类型注解与结构化类型（两个具名类型不能隐式互赋），
// 因此用具名 class + 构造器从 native 结果显式取值转换。
class HostKeyFact {
  readonly type: string;
  readonly sha256Base64: string;

  constructor(type: string, sha256Base64: string) {
    this.type = type;
    this.sha256Base64 = sha256Base64;
  }
}

// connect 的可选参数。
export class ConnectOptions {
  password?: string;  // 显式密码（连接对话框输入），优先于已存密码
  cols: number = 80;  // 初始 PTY 列数
  rows: number = 24;  // 初始 PTY 行数
  // 页面级 TOFU 指纹确认回调（t6 对齐）：本次连接检出首见/变更时优先于 init()
  // 注入的全局回调使用——HostListPage 把挂起中的 FingerprintDialog resolve 传进来。
  verifyHostKey?: HostKeyPromptHandler;
}

export class SessionManager {
  private readonly sessions: Map<number, Session> = new Map();
  private listenerId: number = -1;          // 全局事件总线注册号；-1 = 未注册
  private repo?: HostRepository;
  private vault?: CredentialVault;
  private verifier?: HostKeyVerifier;

  // 由 EntryAbility（或首个页面）在启动时调用一次：注入 context 与指纹确认 UI 回调。
  // 重复调用视为初始化覆盖（测试场景），已连接会话不受影响。
  init(context: common.Context, hostKeyPrompt: HostKeyPromptHandler): void {
    this.repo = HostRepository.getInstance(context); // 单例：与 UI 层共享缓存防双写覆盖
    this.vault = new CredentialVault();
    this.verifier = new HostKeyVerifier(new KnownHostsStore(context), hostKeyPrompt);
  }

  // ---- 查询 ----

  get(sessionId: number): Session | undefined {
    return this.sessions.get(sessionId);
  }

  // 全部活跃会话（创建顺序）。
  list(): Session[] {
    const out: Session[] = [];
    this.sessions.forEach((s: Session) => { out.push(s); });
    return out;
  }

  // ---- 连接全流程：connect → TOFU → auth → openShell ----
  // 任一步失败：走 Closing 收尾（best-effort native disconnect）→ Closed →
  // 移除登记 → 抛 AppError。UI 只见 AppError（§8）。
  async connect(host: Host, opts?: ConnectOptions): Promise<Session> {
    if (this.repo === undefined || this.vault === undefined || this.verifier === undefined) {
      throw new AppError(ErrorCode.SSH_INTERNAL, ErrorOrigin.APP,
        'SessionManager 未初始化，请先在 EntryAbility 调用 init()');
    }
    const options = opts ?? new ConnectOptions();

    const session = new Session(host);
    session.dispatch(SessionEvent.Connect);           // Idle → Connecting

    // ① TCP + KEX + banner（native 内部完成）
    let nativeId = -1;
    let hostKey: HostKeyFact | undefined = undefined;
    try {
      const result = await nativeSsh.sshConnect(host.host, host.port);
      nativeId = result.session;
      hostKey = new HostKeyFact(result.hostKey.type, result.hostKey.sha256Base64);
    } catch (e) {
      session.dispatch(SessionEvent.ConnectFail);     // → Closed
      throw AppError.parseNativeReject(e instanceof Error ? e.message : String(e));
    }
    session.nativeId = nativeId;
    session.connectedAt = Date.now();
    this.ensureListener();
    this.sessions.set(nativeId, session);
    session.dispatch(SessionEvent.ConnectOk);         // → VerifyingHostKey

    // ② TOFU 指纹验证（首见/匹配/变更三分支在 HostKeyVerifier 内）。
    //    指纹来自 sshConnect 结果（native 在 KEX 后即返回 HostKeyInfo，无需二次往返）。
    try {
      const key = hostKey as HostKeyFact;
      await this.verifier.verify(host.host, host.port, key.type, key.sha256Base64,
        host.alias, options.verifyHostKey);
    } catch (e) {
      // 拒绝/变更/存档失败统一走 HostKeyRejected 事件收尾（状态机中两事件同为 → Closing）。
      await this.teardown(session, SessionEvent.HostKeyRejected);
      throw e instanceof AppError ? e : AppError.app(
        ErrorCode.SSH_HOSTKEY, '指纹验证失败', e instanceof Error ? e : undefined);
    }
    session.dispatch(SessionEvent.HostKeyAccepted);   // → Authenticating

    // ③ 认证（M6 仅密码；公钥留接口位，见文件头注释）
    try {
      await this.auth(session, options, this.vault);
    } catch (e) {
      await this.teardown(session, SessionEvent.AuthFail);
      throw e instanceof AppError ? e : AppError.parseNativeReject(
        e instanceof Error ? e.message : String(e));
    }
    session.dispatch(SessionEvent.AuthOk);            // → Ready

    // ④ 打开 shell（term/尺寸用主机档案与调用方参数）
    try {
      const shell = await nativeSsh.sshOpenShell(
        nativeId, host.terminalType, options.cols, options.rows);
      session.shellChannelId = shell.channelId;
      session.channels.push(shell.channelId);
      session.dispatch(SessionEvent.ShellOk);         // Ready（幂等）
    } catch (e) {
      await this.teardown(session, SessionEvent.ShellFail);
      throw AppError.parseNativeReject(e instanceof Error ? e.message : String(e));
    }

    // ⑤ 连接成功落档（排序用）。失败只告警不影响连接结果。
    try {
      await this.repo.markConnected(host.id);
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG,
        'markConnected failed for %{public}s: %{public}s',
        host.id, e instanceof Error ? e.message : String(e));
    }
    return session;
  }

  // 主动断开（幂等：未知/已断开的 sessionId 直接返回）。
  async disconnect(sessionId: number): Promise<void> {
    const session = this.sessions.get(sessionId);
    if (session === undefined) {
      return;
    }
    session.dispatch(SessionEvent.Disconnect);        // → Closing
    await this.teardown(session, SessionEvent.Disconnected);
  }

  // 全量收尾：断开所有会话并注销全局监听（UI 页面 aboutToDisappear / 应用退出时调用）。
  async dispose(): Promise<void> {
    const ids: number[] = [];
    this.sessions.forEach((_s: Session, id: number) => { ids.push(id); });
    for (const id of ids) {
      await this.disconnect(id);
    }
    this.releaseListener();
  }

  // ---- 内部 ----

  // 认证分发。publickey 分支是 M6-5 的接入点：届时取 Credential.publicKeyOpenSsh，
  // 调 NativeSsh 的 signer 形包装（内部走 sign 事件 + HUKS 签名 + submit）。
  private async auth(session: Session, options: ConnectOptions,
    vault: CredentialVault): Promise<void> {
    const host = session.host;
    if (host.authMethod === 'publickey') {
      // 公钥认证（M6-5 接入）：私钥不出 HUKS 的签名桥。
      // KeyStore 取公钥行 + 惰性指纹，signer 收 native 回抛的 (data, algo) 后
      // 按 algo 映射 HUKS 参数完成签名（RFC 8332：RSA 走 PKCS1_V15）。
      if (host.credentialRef === '') {
        throw new AppError(ErrorCode.AUTH_KEY_NOT_FOUND, ErrorOrigin.APP,
          'publickey 模式缺少 credentialRef（主机配置不完整）');
      }
      const keyStore = new KeyStore();
      const entry = await keyStore.get(host.credentialRef);
      if (entry === null) {
        throw new AppError(ErrorCode.AUTH_KEY_NOT_FOUND, ErrorOrigin.APP,
          '密钥条目不存在：' + host.credentialRef);
      }
      const keyType = entry.keyType;
      const signer = (data: ArrayBuffer, algo: string): Promise<ArrayBuffer> => {
        return keyStore.signForSsh(host.credentialRef, keyType, data, algo);
      };
      await sshAuthPublicKey(session.nativeId, host.user,
        entry.publicKeyOpenSsh, signer);
      return;
    }
    let password = options.password;
    if (password === undefined) {
      password = await vault.getPassword(host.id) ?? undefined;
    }
    if (password === undefined) {
      throw new AppError(ErrorCode.STORE_NOT_FOUND, ErrorOrigin.APP,
        '未找到已保存密码，且本次未传入密码');
    }
    await nativeSsh.sshAuthPassword(session.nativeId, host.user, password);
  }

  // 收尾：best-effort native disconnect → 终态 → 移除登记 → 末会话注销监听。
  private async teardown(session: Session, via: SessionEvent): Promise<void> {
    try {
      await nativeSsh.sshDisconnect(session.nativeId);
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG,
        'sshDisconnect best-effort failed (session %{public}d): %{public}s',
        session.nativeId, e instanceof Error ? e.message : String(e));
    }
    session.dispatch(via);                           // → Closed（经 Closing）
    if (session.state !== SessionState.Closed) {
      session.dispatch(SessionEvent.Disconnected);
    }
    this.sessions.delete(session.nativeId);
    if (this.sessions.size === 0) {
      this.releaseListener();
    }
  }

  private ensureListener(): void {
    if (this.listenerId >= 0) {
      return;
    }
    this.listenerId = nativeSsh.addEventListener((e: NativeSshEvent) => {
      const session = this.sessions.get(e.sessionId);
      if (session === undefined) {
        hilog.warn(LOG_DOMAIN, LOG_TAG,
          'event for unknown session %{public}d (kind %{public}s)', e.sessionId, e.kind);
        return;
      }
      session.handleNativeEvent(e);
    });
  }

  private releaseListener(): void {
    if (this.listenerId >= 0) {
      nativeSsh.removeEventListener(this.listenerId);
      this.listenerId = -1;
    }
  }
}

// 模块级单例（架构 §3：不进 AppStorage）。
export const sessionManager = new SessionManager();
