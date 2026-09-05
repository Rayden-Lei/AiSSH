// preferences 文件名与 key 的唯一登记处（架构文档 §5 存储分配表）。
// t2（M6-2）交付。文件名即 preferences 实例名；key 是实例内的存储槽。
// 集中定义的目的：①改 key 名只动这一处；②避免调用方手写字符串拼错；
// ③knownHosts 的 key 前缀与 hosts 的列表 key 都在这里固化，配合字符串字面量
// 序列化，release 属性名混淆不影响数据格式。

export class PrefKeys {
  // ---- preferences 实例（文件）名 ----
  static readonly HOSTS_FILE = 'hosts.v1';            // 主机档案
  static readonly KNOWN_HOSTS_FILE = 'knownHosts.v1'; // 已信任主机指纹（非 secret）
  static readonly SETTINGS_FILE = 'settings.v1';      // 应用设置

  // ---- hosts.v1 内的 key ----
  // 全量主机列表：值为 JSON 字符串数组（每个元素是一个 Host.toJson() 的结果）。
  // 单 key 存全量是为了"列表查询零 N+1"——一次 get 拿到全部，内存过滤排序；
  // 主机量级在几十条，全量重写（put + flush 一次 IO）可接受。
  static readonly HOSTS_LIST = 'hosts.all';

  // ---- settings.v1 内的 key ----
  // 终端渲染引擎：'text'（Text 组件兜底）| 'canvas'（Canvas + 字形图集）。
  static readonly TERMINAL_RENDERER = 'terminal.renderer';

  // ---- knownHosts.v1 内的 key 前缀 ----
  // 每台主机一条：kh.<host>:<port>，值为 KnownHostEntry 的 JSON。
  static readonly KNOWN_HOST_PREFIX = 'kh.';

  // knownHosts 的 key 拼接：kh.<host>:<port>。
  static knownHostKey(host: string, port: number): string {
    return PrefKeys.KNOWN_HOST_PREFIX + host + ':' + port.toString();
  }
}
