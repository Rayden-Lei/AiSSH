// 已信任主机指纹存储（preferences:knownHosts.v1，架构文档 §5 存储分配表第二行）。
// t2（M6-2）交付。指纹非 secret，按 §5 落 preferences 而非 Asset Kit。
// 粒度：kh.<host>:<port> 每台主机一条，值 {type, sha256Base64} 的 JSON。
// TOFU 流程（§5）：HostKeyVerifier 首见 → 存 save；重连 → get 比对；
// 指纹变更弹窗的 "Replace and continue" → save 覆盖（审计 row 在 M6 后续 UI 补）。

import { hilog } from '@kit.PerformanceAnalysisKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { AppError, ErrorOrigin } from '../core/errors/AppError';
import { ErrorCode } from '../core/errors/ErrorCode';
import { PrefKeys } from './PrefKeys';

const LOG_DOMAIN: number = 0x0610; // M6 存储层
const LOG_TAG = 'AiSSH.Storage';

// 一条已信任指纹。type 形如 'ssh-ed25519' / 'rsa-sha2-255'（native HostKeyInfo.type 原样透传）；
// sha256Base64 为主机公钥 SHA-256 的 base64（无 'SHA256:' 前缀，与 NAPI 契约一致）。
export class KnownHostEntry {
  type: string = '';
  sha256Base64: string = '';

  constructor(type: string, sha256Base64: string) {
    this.type = type;
    this.sha256Base64 = sha256Base64;
  }

  toJson(): string {
    const obj: Record<string, Object> = {
      'type': this.type,
      'sha256Base64': this.sha256Base64
    };
    return JSON.stringify(obj);
  }
}

export class KnownHostsStore {
  private readonly context: common.Context;
  private prefs?: preferences.Preferences; // 懒打开，进程内复用

  constructor(context: common.Context) {
    this.context = context;
  }

  // 取指定 host:port 的已信任指纹；未信任过返回 null。
  // 条目损坏时告警并返回 null（等价"首见"，TOFU 会重新弹确认，用户可自愈）。
  async get(host: string, port: number): Promise<KnownHostEntry | null> {
    this.checkArgs(host, port);
    const prefs = await this.ensurePrefs();
    const key = PrefKeys.knownHostKey(host, port);
    let raw = '';
    try {
      raw = await prefs.get(key, '') as string;
    } catch (e) {
      const cause = e instanceof Error ? e : undefined;
      throw new AppError(ErrorCode.STORE_PREF_READ, ErrorOrigin.APP,
        '读取 ' + key + ' 失败', false, cause);
    }
    if (raw === '') {
      return null;
    }
    try {
      const obj = JSON.parse(raw) as Record<string, Object>;
      const type = String(obj['type'] ?? '');
      const sha256Base64 = String(obj['sha256Base64'] ?? '');
      if (type === '' || sha256Base64 === '') {
        throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
          'knownHost 条目缺字段: ' + key);
      }
      return new KnownHostEntry(type, sha256Base64);
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      hilog.warn(LOG_DOMAIN, LOG_TAG,
        'skip corrupted knownHost entry %{public}s: %{public}s', key, msg);
      return null;
    }
  }

  // 保存/覆盖指纹（TOFU 首见确认后、以及"Replace and continue"二确后都走这里）。
  async save(host: string, port: number, entry: KnownHostEntry): Promise<void> {
    this.checkArgs(host, port);
    if (entry.type === '' || entry.sha256Base64 === '') {
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'knownHost 条目字段为空');
    }
    const prefs = await this.ensurePrefs();
    const key = PrefKeys.knownHostKey(host, port);
    try {
      await prefs.put(key, entry.toJson());
      await prefs.flush();
    } catch (e) {
      const cause = e instanceof Error ? e : undefined;
      throw new AppError(ErrorCode.STORE_PREF_WRITE, ErrorOrigin.APP,
        '写入 ' + key + ' 失败', false, cause);
    }
  }

  // 删除指纹（移除主机时联动清理）。preferences delete 对不存在的 key 不报错，
  // 因此本方法天然幂等，删除不存在的条目视为成功。
  async remove(host: string, port: number): Promise<void> {
    this.checkArgs(host, port);
    const prefs = await this.ensurePrefs();
    const key = PrefKeys.knownHostKey(host, port);
    try {
      await prefs.delete(key);
      await prefs.flush();
    } catch (e) {
      const cause = e instanceof Error ? e : undefined;
      throw new AppError(ErrorCode.STORE_PREF_WRITE, ErrorOrigin.APP,
        '删除 ' + key + ' 失败', false, cause);
    }
  }

  // ---- 内部 ----

  private checkArgs(host: string, port: number): void {
    if (host === '' || !Number.isInteger(port) || port < 1 || port > 65535) {
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'knownHost 参数非法: host=' + host + ' port=' + port.toString());
    }
  }

  private async ensurePrefs(): Promise<preferences.Preferences> {
    if (this.prefs === undefined) {
      try {
        this.prefs = await preferences.getPreferences(this.context, PrefKeys.KNOWN_HOSTS_FILE);
      } catch (e) {
        const cause = e instanceof Error ? e : undefined;
        throw new AppError(ErrorCode.STORE_PREF_READ, ErrorOrigin.APP,
          '打开 preferences ' + PrefKeys.KNOWN_HOSTS_FILE + ' 失败', false, cause);
      }
    }
    return this.prefs;
  }
}
