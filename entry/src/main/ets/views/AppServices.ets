// UI 层服务定位器（t6 / M6-6 交付）。
// HostRepository 必须走 getInstance 单例（内存缓存实例级 + 全量覆盖写，
// 双实例会互相覆盖丢数据）；SessionManager.init 内部同样走 getInstance，
// 两边共享同一实例。CredentialVault / KnownHostsStore 无内存缓存，
// 多实例无害，容器持有纯粹为调用方便。

import { common } from '@kit.AbilityKit';
import { HostRepository } from '../storage/HostRepository';
import { CredentialVault } from '../storage/CredentialVault';
import { KnownHostsStore } from '../storage/KnownHostsStore';
import { HostKeyPromptHandler, HostKeyPromptInfo, HostKeyDecision } from '../core/ssh/HostKeyVerifier';

// 进程级共享服务容器。
export class AppServices {
  readonly hostRepo: HostRepository;
  readonly vault: CredentialVault;
  readonly knownHosts: KnownHostsStore;

  constructor(context: common.Context) {
    this.hostRepo = HostRepository.getInstance(context); // 单例（见文件头）
    this.vault = new CredentialVault();
    this.knownHosts = new KnownHostsStore(context);
  }
}

// 惰性单例（首个调用方传 context 完成初始化；后续调用忽略 context 参数）。
let instance: AppServices | null = null;

export function appServices(context: common.Context): AppServices {
  if (instance === null) {
    instance = new AppServices(context);
  }
  return instance;
}

// init 的兜底 TOFU prompt：一律拒绝（安全默认——宁阻断不静默放行）。
// 真正的弹窗交互由 HostListPage 经 ConnectOptions.verifyHostKey per-call 注入
// （t3 对齐接口：per-call 回调优先于 init 注入的全局回调）。
export function defaultHostKeyPrompt(): HostKeyPromptHandler {
  return (_info: HostKeyPromptInfo): Promise<HostKeyDecision> => {
    return Promise.resolve(HostKeyDecision.REJECT);
  };
}
