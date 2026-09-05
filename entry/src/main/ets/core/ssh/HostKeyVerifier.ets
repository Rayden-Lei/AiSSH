// TOFU 主机指纹验证器（架构文档 §5 TOFU 流程）。
// t3（M6-3）交付。三分支：
//   首见（store 无记录）→ 通知 UI 等待确认 → 接受则存档，拒绝则抛 SSH_HOSTKEY_REJECTED
//   匹配（type + sha256 都一致）→ 静默通过
//   变更（有记录但不一致）→ 通知 UI（红色阻塞 + 二次确认由 UI 层实现）→
//         接受覆盖则存档，拒绝则抛 SSH_HOSTKEY_MISMATCH（阻断，绝不静默放行）
// UI 交互通过构造注入的 prompt 回调完成，本文件零 ArkUI import。
// §5 要求的"变更写审计 row"落在 KnownHostsStore 覆盖写 + hilog 记录，UI 弹窗细节属 t6。

import { hilog } from '@kit.PerformanceAnalysisKit';
import { KnownHostsStore, KnownHostEntry } from '../../storage/KnownHostsStore';
import { AppError, ErrorOrigin } from '../errors/AppError';
import { ErrorCode } from '../errors/ErrorCode';

const LOG_DOMAIN: number = 0x0620; // M6 会话层
const LOG_TAG = 'AiSSH.Session';

// UI 对指纹确认弹窗的决议。
export enum HostKeyDecision {
  ACCEPT = 'accept',
  REJECT = 'reject'
}

// 给 UI 的指纹确认信息。firstSeen 区分"首见确认"与"变更警告"两种文案/配色。
// old* 与 alias 供 UI 的变更态弹窗使用（t6 对齐）：old* = 已存指纹（首见时为空串），
// alias = 变更二确的期待输入（Host.alias，空则 UI 自行兜底 Host.host）。
export class HostKeyPromptInfo {
  host: string = '';
  port: number = 22;
  keyType: string = '';        // 如 'ssh-ed25519'（native HostKeyInfo.type 透传）
  sha256Base64: string = '';   // SHA-256 指纹 base64（无前缀，与 NAPI 契约一致）
  firstSeen: boolean = true;   // true=首见确认；false=指纹变更（阻断级警告）
  oldKeyType: string = '';     // 变更态：已存的密钥类型（首见为空串）
  oldSha256Base64: string = '';// 变更态：已存指纹（首见为空串）
  alias: string = '';          // 变更二确期待输入（Host.alias；空则 UI 兜底 host）
}

// UI 注入的确认回调：展示弹窗，等待用户选择。返回 Promise 以支持异步等待点击。
export type HostKeyPromptHandler = (info: HostKeyPromptInfo) => Promise<HostKeyDecision>;

export class HostKeyVerifier {
  private readonly store: KnownHostsStore;
  private readonly prompt: HostKeyPromptHandler;

  constructor(store: KnownHostsStore, prompt: HostKeyPromptHandler) {
    this.store = store;
    this.prompt = prompt;
  }

  // 验证一条刚拿到的主机指纹。通过则正常返回（首见/变更接受时已完成存档）；
  // 拒绝或变更阻断时抛 AppError（SSH_HOSTKEY_REJECTED / SSH_HOSTKEY_MISMATCH），
  // 由调用方（SessionManager.connect）走 Closing 收尾。
  // alias 用于变更态二确文案（UI 弹窗期待用户重输的值）；promptOverride 允许
  // 单次连接注入页面级回调（ConnectOptions.verifyHostKey），缺省用构造注入的。
  async verify(host: string, port: number, keyType: string, sha256Base64: string,
    alias: string, promptOverride?: HostKeyPromptHandler): Promise<void> {
    const stored = await this.store.get(host, port);

    if (stored === null) {
      // ---- 分支一：首见 ----
      return this.confirmAndSave(host, port, keyType, sha256Base64, true, alias, null, promptOverride);
    }
    if (stored.type === keyType && stored.sha256Base64 === sha256Base64) {
      // ---- 分支二：匹配，静默通过 ----
      return;
    }
    // ---- 分支三：变更（阻断级）----
    hilog.warn(LOG_DOMAIN, LOG_TAG,
      'host key CHANGED %{public}s:%{public}d (stored %{public}s, got %{public}s)',
      host, port, stored.sha256Base64, sha256Base64);
    return this.confirmAndSave(host, port, keyType, sha256Base64, false, alias, stored, promptOverride);
  }

  // ---- 内部 ----

  // 弹确认 → ACCEPT 则存档（变更时为覆盖写），REJECT 则按分支抛对应错误。
  private async confirmAndSave(host: string, port: number, keyType: string,
    sha256Base64: string, firstSeen: boolean, alias: string,
    previous: KnownHostEntry | null,
    promptOverride?: HostKeyPromptHandler): Promise<void> {
    const info = new HostKeyPromptInfo();
    info.host = host;
    info.port = port;
    info.keyType = keyType;
    info.sha256Base64 = sha256Base64;
    info.firstSeen = firstSeen;
    info.alias = alias;
    if (previous !== null) {
      info.oldKeyType = previous.type;
      info.oldSha256Base64 = previous.sha256Base64;
    }

    let decision: HostKeyDecision;
    try {
      decision = await (promptOverride ?? this.prompt)(info);
    } catch (e) {
      // UI 回调异常（弹窗崩溃/超时）：当拒绝处理，宁阻断不放过。
      const cause = e instanceof Error ? e : undefined;
      throw new AppError(
        firstSeen ? ErrorCode.SSH_HOSTKEY_REJECTED : ErrorCode.SSH_HOSTKEY_MISMATCH,
        ErrorOrigin.APP, '指纹确认回调异常，按拒绝处理', false, cause);
    }

    if (decision !== HostKeyDecision.ACCEPT) {
      throw new AppError(
        firstSeen ? ErrorCode.SSH_HOSTKEY_REJECTED : ErrorCode.SSH_HOSTKEY_MISMATCH,
        ErrorOrigin.APP,
        firstSeen ? '用户拒绝首见主机指纹' : '用户拒绝变更后的主机指纹');
    }

    // 接受：存档（首见=新增，变更=覆盖）。§5 审计：变更覆盖留 hilog 痕迹。
    if (previous !== null) {
      hilog.info(LOG_DOMAIN, LOG_TAG,
        'host key REPLACED %{public}s:%{public}d old=%{public}s new=%{public}s',
        host, port, previous.sha256Base64, sha256Base64);
    }
    await this.store.save(host, port, new KnownHostEntry(keyType, sha256Base64));
  }
}
