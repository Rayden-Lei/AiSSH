// 主机档案仓库（preferences:hosts.v1，架构文档 §5 存储分配表第一行）。
// t2（M6-2）交付。
// 读路径：首次访问懒加载一次（单 key 全量 get）后常驻内存缓存，list/get 全部
// 走内存过滤——零 N+1；写路径：每次变更一次性 put 全量 + flush，不在循环内发 IO。
// 单条数据损坏（Host.fromJson 抛 STORE_DATA）只跳过该条并 hilog 告警，
// 不让一条坏数据炸掉整个列表加载；跳过行为有日志可查，不算吞错。
//
// !!必须单例使用（getInstance）!!：内存缓存是实例级的，而 persist 是全量覆盖写——
// 双实例下 A 实例的陈旧缓存会在 markConnected 等写路径上抹掉 B 实例刚落盘的新增
// 主机（数据丢失级 bug，ui-engineer T6 接入时发现）。SessionManager 与 UI 层一律
// 走 getInstance(context)；构造器保留仅为兼容既有签名，新代码禁止直接 new。

import { hilog } from '@kit.PerformanceAnalysisKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { Host } from '../types/Host';
import { AppError, ErrorOrigin } from '../core/errors/AppError';
import { ErrorCode } from '../core/errors/ErrorCode';
import { PrefKeys } from './PrefKeys';

const LOG_DOMAIN: number = 0x0610; // M6 存储层（替换脚手架占位 0x0000）
const LOG_TAG = 'AiSSH.Storage';

export class HostRepository {
  // 模块级唯一实例（见文件头注释：双实例会全量覆盖丢数据）。
  private static instance?: HostRepository;

  // 进程内统一入口：SessionManager.init 与 UI 层（HostListPage 等）都必须走这里。
  static getInstance(context: common.Context): HostRepository {
    if (HostRepository.instance === undefined) {
      HostRepository.instance = new HostRepository(context);
    }
    return HostRepository.instance;
  }

  private readonly context: common.Context;
  private prefs?: preferences.Preferences; // 懒打开，进程内复用
  private hosts: Host[] = [];                  // 全量内存缓存
  private loaded: boolean = false;

  constructor(context: common.Context) {
    this.context = context;
  }

  // ---- 查询（全内存，零额外 IO）----

  // 全部主机，按 lastConnectedAt 倒序（从未连过的 0 自然沉底）；
  // 时间相同按 alias 升序保证列表稳定。返回排序副本，不动缓存本身。
  async list(): Promise<Host[]> {
    await this.ensureLoaded();
    const sorted = this.hosts.slice();
    sorted.sort((a: Host, b: Host): number => {
      if (b.lastConnectedAt !== a.lastConnectedAt) {
        return b.lastConnectedAt - a.lastConnectedAt;
      }
      return a.alias < b.alias ? -1 : (a.alias > b.alias ? 1 : 0);
    });
    return sorted;
  }

  // 按 id 精确查找；不存在返回 null（调用方决定是否当错误处理）。
  async get(id: string): Promise<Host | null> {
    await this.ensureLoaded();
    for (const h of this.hosts) {
      if (h.id === id) {
        return h;
      }
    }
    return null;
  }

  // ---- 变更（内存更新 + 一次性全量落盘）----

  // 新增或更新（按 id upsert）。id 为空时生成新 id（时间戳+随机后缀，任务约定）。
  // 返回落库后的 Host（含生成的 id），调用方用它建立关联（如 credentialRef）。
  async save(host: Host): Promise<Host> {
    await this.ensureLoaded();
    const target = host;
    if (target.id === '') {
      target.id = HostRepository.newId();
    }
    let replaced = false;
    for (let i = 0; i < this.hosts.length; i++) {
      if (this.hosts[i].id === target.id) {
        this.hosts[i] = target;
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      this.hosts.push(target);
    }
    await this.persist();
    return target;
  }

  // 删除指定 id 的主机（密码条目的清理由调用方协调 CredentialVault，此处只管档案）。
  // id 不存在时抛 STORE_NOT_FOUND，不静默成功。
  async remove(id: string): Promise<void> {
    await this.ensureLoaded();
    const before = this.hosts.length;
    this.hosts = this.hosts.filter((h: Host): boolean => h.id !== id);
    if (this.hosts.length === before) {
      throw new AppError(ErrorCode.STORE_NOT_FOUND, ErrorOrigin.APP,
        'Host 不存在: ' + id);
    }
    await this.persist();
  }

  // 连接成功后刷新 lastConnectedAt（列表排序依据）。id 不存在抛 STORE_NOT_FOUND。
  async markConnected(id: string): Promise<void> {
    const found = await this.get(id);
    if (found === null) {
      throw new AppError(ErrorCode.STORE_NOT_FOUND, ErrorOrigin.APP,
        'Host 不存在: ' + id);
    }
    found.lastConnectedAt = Date.now();
    await this.persist();
  }

  // ---- 内部 ----

  // id 生成：时间戳(36 进制) + 随机后缀，进程内碰撞概率可忽略；
  // 全程字符串拼接，不依赖 Math.random 之外的熵源（真机无更好选择）。
  static newId(): string {
    return Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
  }

  private async ensurePrefs(): Promise<preferences.Preferences> {
    if (this.prefs === undefined) {
      try {
        this.prefs = await preferences.getPreferences(this.context, PrefKeys.HOSTS_FILE);
      } catch (e) {
        const cause = e instanceof Error ? e : undefined;
        throw new AppError(ErrorCode.STORE_PREF_READ, ErrorOrigin.APP,
          '打开 preferences ' + PrefKeys.HOSTS_FILE + ' 失败', false, cause);
      }
    }
    return this.prefs;
  }

  // 首次访问一次性加载全量；此后所有查询都走内存缓存。
  private async ensureLoaded(): Promise<void> {
    if (this.loaded) {
      return;
    }
    const prefs = await this.ensurePrefs();
    let raw = '';
    try {
      raw = await prefs.get(PrefKeys.HOSTS_LIST, '[]') as string;
    } catch (e) {
      const cause = e instanceof Error ? e : undefined;
      throw new AppError(ErrorCode.STORE_PREF_READ, ErrorOrigin.APP,
        '读取 ' + PrefKeys.HOSTS_LIST + ' 失败', false, cause);
    }
    let items: string[] = [];
    try {
      items = JSON.parse(raw) as string[];
    } catch (e) {
      const cause = e instanceof Error ? e : undefined;
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'hosts 列表 JSON 损坏', false, cause);
    }
    const parsed: Host[] = [];
    for (const item of items) {
      try {
        parsed.push(Host.fromJson(item));
      } catch (e) {
        // 单条损坏只跳过并告警，保住其余主机可用（行为见文件头注释）。
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'skip corrupted host entry: %{public}s',
          (e as AppError).message);
      }
    }
    this.hosts = parsed;
    this.loaded = true;
  }

  // 全量落盘：一次 put + 一次 flush（唯一 IO 点）。
  private async persist(): Promise<void> {
    const prefs = await this.ensurePrefs();
    const payload = JSON.stringify(this.hosts.map((h: Host): string => h.toJson()));
    try {
      await prefs.put(PrefKeys.HOSTS_LIST, payload);
      await prefs.flush();
    } catch (e) {
      const cause = e instanceof Error ? e : undefined;
      throw new AppError(ErrorCode.STORE_PREF_WRITE, ErrorOrigin.APP,
        '写入 ' + PrefKeys.HOSTS_LIST + ' 失败', false, cause);
    }
  }
}
