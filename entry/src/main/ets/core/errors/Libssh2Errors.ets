// libssh2 LIBSSH2_ERROR_* 错误码翻译表（架构文档 §8）。
// 数据源：vendored libssh2 1.11.1 include/libssh2.h 的错误码定义区
// （-1 .. -54；-18 的别名 PUBLICKEY_UNRECOGNIZED 共用同码，不单列）。
// 供 core/napi/NativeSsh.ets 在 native 上报 errorCode 后查表折射成 AppError；
// 本文件只做映射，不做 IO、不依赖 ArkUI。

import { ErrorCode } from './ErrorCode';

// 非阻塞"未就绪"，语义上不是错误（native 事件循环内部消化）。
// 若它意外穿透到 JS 层，查表会得到 SSH_INTERNAL + retryable，调用方可识别码值忽略。
export const LIBSSH2_ERROR_EAGAIN = -37;

// 一条 libssh2 错误码的折射结果。
export class Libssh2ErrorEntry {
  readonly code: ErrorCode;    // 折射后的统一错误码
  readonly retryable: boolean; // 是否默认可重试
  readonly text: string;       // 语义说明（拼进 AppError message）

  constructor(code: ErrorCode, retryable: boolean, text: string) {
    this.code = code;
    this.retryable = retryable;
    this.text = text;
  }
}

// libssh2 错误码 → AppError 折射条目。未知码兜底为 SSH_INTERNAL。
export function lookupLibssh2Error(libssh2Code: number): Libssh2ErrorEntry {
  switch (libssh2Code) {
    case -1: return new Libssh2ErrorEntry(ErrorCode.NET_IO, false, 'socket 通用错误');
    case -2: return new Libssh2ErrorEntry(ErrorCode.SSH_BANNER, false, '接收 banner 失败');
    case -3: return new Libssh2ErrorEntry(ErrorCode.SSH_BANNER, false, '发送 banner 失败');
    case -4: return new Libssh2ErrorEntry(ErrorCode.SSH_PROTOCOL, false, 'MAC 校验失败');
    case -5: return new Libssh2ErrorEntry(ErrorCode.SSH_KEX, false, '密钥交换失败');
    case -6: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, '内存分配失败');
    case -7: return new Libssh2ErrorEntry(ErrorCode.NET_IO, false, 'socket 发送失败');
    case -8: return new Libssh2ErrorEntry(ErrorCode.SSH_KEX, false, '密钥交换失败');
    case -9: return new Libssh2ErrorEntry(ErrorCode.NET_TIMEOUT, true, '操作超时');
    case -10: return new Libssh2ErrorEntry(ErrorCode.SSH_HOSTKEY, false, '主机密钥初始化失败');
    case -11: return new Libssh2ErrorEntry(ErrorCode.SSH_HOSTKEY, false, '主机密钥签名失败');
    case -12: return new Libssh2ErrorEntry(ErrorCode.SSH_PROTOCOL, false, '解密失败');
    case -13: return new Libssh2ErrorEntry(ErrorCode.NET_CLOSED, false, '连接已断开');
    case -14: return new Libssh2ErrorEntry(ErrorCode.SSH_PROTOCOL, false, 'SSH 协议错误');
    case -15: return new Libssh2ErrorEntry(ErrorCode.AUTH_EXPIRED, false, '密码已过期');
    case -16: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, '文件操作失败');
    case -17: return new Libssh2ErrorEntry(ErrorCode.AUTH_METHOD_UNAVAILABLE, false, '无可用认证方法');
    case -18: return new Libssh2ErrorEntry(ErrorCode.AUTH_FAILED, false, '认证失败');
    case -19: return new Libssh2ErrorEntry(ErrorCode.AUTH_PUBLICKEY_REJECTED, false, '公钥未被服务器认可');
    case -20: return new Libssh2ErrorEntry(ErrorCode.SSH_CHANNEL_OPEN, false, '通道打开失败（乱序请求）');
    case -21: return new Libssh2ErrorEntry(ErrorCode.SSH_CHANNEL_OPEN, false, '通道打开失败');
    case -22: return new Libssh2ErrorEntry(ErrorCode.SSH_CHANNEL_REQUEST, false, '通道请求被拒');
    case -23: return new Libssh2ErrorEntry(ErrorCode.SSH_CHANNEL_CLOSED, false, '服务器未知该通道');
    case -24: return new Libssh2ErrorEntry(ErrorCode.SSH_IO, false, '通道窗口超限（流控）');
    case -25: return new Libssh2ErrorEntry(ErrorCode.SSH_PROTOCOL, false, '通道包超长');
    case -26: return new Libssh2ErrorEntry(ErrorCode.SSH_CHANNEL_CLOSED, false, '通道已关闭');
    case -27: return new Libssh2ErrorEntry(ErrorCode.SSH_CHANNEL_CLOSED, false, '通道 EOF 已发送');
    case -28: return new Libssh2ErrorEntry(ErrorCode.SSH_PROTOCOL, false, 'SCP 协议错误');
    case -29: return new Libssh2ErrorEntry(ErrorCode.SSH_PROTOCOL, false, '压缩错误');
    case -30: return new Libssh2ErrorEntry(ErrorCode.NET_TIMEOUT, true, 'socket 超时');
    case -31: return new Libssh2ErrorEntry(ErrorCode.SFTP_PROTOCOL, false, 'SFTP 协议错误');
    case -32: return new Libssh2ErrorEntry(ErrorCode.SSH_CHANNEL_REQUEST, true, '请求被拒（服务器限流，可稍后重试）');
    case -33: return new Libssh2ErrorEntry(ErrorCode.AUTH_METHOD_UNAVAILABLE, false, '认证方法不受支持');
    case -34: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, '参数无效');
    case -35: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, 'poll 类型无效');
    case -36: return new Libssh2ErrorEntry(ErrorCode.AUTH_PUBLICKEY_REJECTED, false, '公钥认证协议错误');
    case -37: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, true, '非阻塞未就绪（EAGAIN）');
    case -38: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, '缓冲区过小');
    case -39: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, 'API 误用');
    case -40: return new Libssh2ErrorEntry(ErrorCode.SSH_PROTOCOL, false, '压缩失败');
    case -41: return new Libssh2ErrorEntry(ErrorCode.SSH_PROTOCOL, false, '数据越界');
    case -42: return new Libssh2ErrorEntry(ErrorCode.AUTH_FAILED, false, 'agent 协议错误');
    case -43: return new Libssh2ErrorEntry(ErrorCode.NET_IO, false, 'socket 接收失败');
    case -44: return new Libssh2ErrorEntry(ErrorCode.SSH_PROTOCOL, false, '加密失败');
    case -45: return new Libssh2ErrorEntry(ErrorCode.NET_IO, false, '无效 socket');
    case -46: return new Libssh2ErrorEntry(ErrorCode.SSH_HOSTKEY, false, 'known hosts 校验失败');
    case -47: return new Libssh2ErrorEntry(ErrorCode.SSH_IO, false, '通道窗口已满（流控等待）');
    case -48: return new Libssh2ErrorEntry(ErrorCode.AUTH_PUBLICKEY_REJECTED, false, '密钥文件认证失败');
    case -49: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, '随机数生成失败');
    case -50: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, '缺少认证 banner（非致命）');
    case -51: return new Libssh2ErrorEntry(ErrorCode.SSH_KEX, false, '算法不受支持');
    case -52: return new Libssh2ErrorEntry(ErrorCode.SSH_PROTOCOL, false, 'MAC 失败');
    case -53: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, '哈希初始化失败');
    case -54: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, '哈希计算失败');
    default: return new Libssh2ErrorEntry(ErrorCode.SSH_INTERNAL, false, 'libssh2 未知错误码 ' + libssh2Code);
  }
}
