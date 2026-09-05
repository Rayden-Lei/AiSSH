// M6 统一错误码（架构文档 §8 错误折射层）。
// 五个前缀域，对应五类失败来源：
//   NET_*   —— socket / 网络层（errno 折射）
//   SSH_*   —— SSH 协议与会话层（banner / KEX / 通道 / host key）
//   AUTH_*  —— 用户认证（密码 / 公钥 / HUKS 签名桥）
//   SFTP_*  —— SFTP 子系统（M7 启用，先占位）
//   STORE_* —— 持久化层（preferences / Asset Kit / HUKS KeyStore）
// 枚举值即对外呈现的字符串（日志、UI、Toast 直接使用），值与成员名保持一致，
// 即使 release 混淆改写成员名，值本身也是字符串字面量不受影响。

export enum ErrorCode {
  // ---- 网络层（socket errno → AppError.fromErrno）----
  NET_UNREACHABLE = 'NET_UNREACHABLE',   // DNS 解析失败 / 连接被拒 / 路由不可达
  NET_TIMEOUT = 'NET_TIMEOUT',           // 连接或 IO 超时（ETIMEDOUT / EAGAIN）
  NET_CLOSED = 'NET_CLOSED',             // 连接已被对端关闭（ECONNRESET / EPIPE）
  NET_IO = 'NET_IO',                     // 其他 socket 读写错误
  NET_PERMISSION = 'NET_PERMISSION',     // 缺少 INTERNET 权限（EACCES）

  // ---- SSH 协议与会话层 ----
  SSH_BANNER = 'SSH_BANNER',             // banner 收发失败
  SSH_KEX = 'SSH_KEX',                   // 密钥交换失败 / 算法协商失败
  SSH_PROTOCOL = 'SSH_PROTOCOL',         // 协议格式 / MAC / 加解密错误
  SSH_HOSTKEY = 'SSH_HOSTKEY',           // 主机密钥处理失败（init / sign / known hosts）
  SSH_HOSTKEY_MISMATCH = 'SSH_HOSTKEY_MISMATCH', // TOFU：指纹与已存条目不一致
  SSH_HOSTKEY_REJECTED = 'SSH_HOSTKEY_REJECTED', // TOFU：用户拒绝首见指纹
  SSH_CHANNEL_OPEN = 'SSH_CHANNEL_OPEN', // 通道打开失败
  SSH_CHANNEL_CLOSED = 'SSH_CHANNEL_CLOSED',     // 通道已关闭 / 服务器未知该通道
  SSH_CHANNEL_REQUEST = 'SSH_CHANNEL_REQUEST',   // 通道请求（PTY / shell / exec）被拒
  SSH_IO = 'SSH_IO',                     // 通道流控（window exceeded / window full）
  SSH_INTERNAL = 'SSH_INTERNAL',         // native 层意外（内存 / 参数 / 未分类）

  // ---- 用户认证 ----
  AUTH_FAILED = 'AUTH_FAILED',                    // 通用认证失败（含密码错误）
  AUTH_METHOD_UNAVAILABLE = 'AUTH_METHOD_UNAVAILABLE', // 服务器不支持该认证方法
  AUTH_EXPIRED = 'AUTH_EXPIRED',                  // 密码已过期
  AUTH_PUBLICKEY_REJECTED = 'AUTH_PUBLICKEY_REJECTED', // 公钥被服务器拒绝
  AUTH_SIGN_FAILED = 'AUTH_SIGN_FAILED',          // HUKS 签名桥失败（signer 回调内部）
  AUTH_KEY_NOT_FOUND = 'AUTH_KEY_NOT_FOUND',      // credentialRef 指向的密钥不存在

  // ---- SFTP（M7 启用，提前占位）----
  SFTP_OP_FAILED = 'SFTP_OP_FAILED',     // 通用 SFTP 操作失败
  SFTP_PROTOCOL = 'SFTP_PROTOCOL',       // SFTP 协议层错误
  SFTP_NOT_FOUND = 'SFTP_NOT_FOUND',     // 远端路径不存在
  SFTP_PERMISSION_DENIED = 'SFTP_PERMISSION_DENIED', // 远端权限拒绝

  // ---- 持久化层 ----
  STORE_PREF_READ = 'STORE_PREF_READ',           // preferences 读取失败
  STORE_PREF_WRITE = 'STORE_PREF_WRITE',         // preferences 写入 / 删除 / flush 失败
  STORE_ASSET_PUT = 'STORE_ASSET_PUT',           // Asset Kit 写入失败
  STORE_ASSET_GET = 'STORE_ASSET_GET',           // Asset Kit 查询 / 读取失败
  STORE_ASSET_REMOVE = 'STORE_ASSET_REMOVE',     // Asset Kit 删除失败
  STORE_HUKS_GENERATE = 'STORE_HUKS_GENERATE',   // HUKS 生成密钥失败
  STORE_HUKS_SIGN = 'STORE_HUKS_SIGN',           // HUKS 签名失败
  STORE_HUKS_EXPORT = 'STORE_HUKS_EXPORT',       // HUKS 导出公钥失败
  STORE_HUKS_DELETE = 'STORE_HUKS_DELETE',       // HUKS 删除密钥失败
  STORE_NOT_FOUND = 'STORE_NOT_FOUND',           // 条目不存在（host / credential / known host）
  STORE_INVALID_DATA = 'STORE_INVALID_DATA'      // 持久化数据形状损坏（DTO 反序列化失败）
}

// 各错误码的默认可重试性。构造 AppError 时不显式指定 retryable 即用此默认。
// 判定原则：只有"稍后再试可能自己恢复"的瞬时故障默认可重试；
// 认证失败、协议错误、持久化错误一律默认不可重试，避免 UI 误导用户。
export function defaultRetryable(code: ErrorCode): boolean {
  switch (code) {
    case ErrorCode.NET_TIMEOUT:
    case ErrorCode.NET_UNREACHABLE:
      return true;
    default:
      return false;
  }
}
