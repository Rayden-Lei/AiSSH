// 应用统一错误（架构文档 §8：UI 只见 AppError）。
// 四要素：code（统一错误码）/ origin（失败来源域）/ cause（底层异常）/ retryable（默认可重试性）。
// 来源折射约定：
//   libssh2 —— native 上报 LIBSSH2_ERROR_* 后查 Libssh2Errors 表（AppError.fromLibssh2）
//   socket  —— socket errno（AppError.fromErrno）
//   asset   —— Asset Kit BusinessError（storage 层包装，AppError.fromAsset）
//   huks    —— HUKS BusinessError（storage 层包装，AppError.fromHuks）
//   app     —— ArkTS 自身逻辑错误（AppError.app）
// M4 现状的 native Promise reject 只有字符串 message（SshSession.cpp 的
// "op: <libssh2 message>" 或 "op: errno=N (strerror)" 两种格式），
// parseNativeReject() 负责把它折射成 AppError，等 native 补上 errorCode 字段后
// 改走 fromLibssh2 / fromErrno 精确路径。

import { ErrorCode, defaultRetryable } from './ErrorCode';
import { lookupLibssh2Error } from './Libssh2Errors';

// 失败来源域（架构文档 §8 的 origin 枚举）。
export enum ErrorOrigin {
  LIBSSH2 = 'libssh2',
  SOCKET = 'socket',
  ASSET = 'asset',
  HUKS = 'huks',
  APP = 'app'
}

export class AppError extends Error {
  readonly code: ErrorCode;        // 统一错误码
  readonly origin: ErrorOrigin;    // 失败来源域
  readonly cause?: Error;          // 底层异常（BusinessError / 原始 Error），可能缺省
  readonly retryable: boolean;     // 默认可重试性（可被调用方显式覆盖）

  constructor(code: ErrorCode, origin: ErrorOrigin, message: string,
              retryable?: boolean, cause?: Error) {
    super(message);
    this.name = 'AppError';
    this.code = code;
    this.origin = origin;
    this.retryable = retryable ?? defaultRetryable(code);
    this.cause = cause;
  }

  // 面向日志的紧凑描述。
  summarize(): string {
    return '[' + this.origin + '/' + this.code + (this.retryable ? '/retryable' : '') + '] ' + this.message;
  }

  // ---- ArkTS 应用层自身的逻辑错误 ----
  static app(code: ErrorCode, message: string, cause?: Error): AppError {
    return new AppError(code, ErrorOrigin.APP, message, undefined, cause);
  }

  // ---- native 上报 libssh2 错误码（查 Libssh2Errors 翻译表）----
  static fromLibssh2(libssh2Code: number, detail?: string): AppError {
    const entry = lookupLibssh2Error(libssh2Code);
    const message = detail !== undefined && detail !== ''
      ? 'libssh2(' + libssh2Code + '): ' + entry.text + ' — ' + detail
      : 'libssh2(' + libssh2Code + '): ' + entry.text;
    return new AppError(entry.code, ErrorOrigin.LIBSSH2, message, entry.retryable);
  }

  // ---- socket errno（Linux errno 值，native 与 OHOS 侧一致）----
  static fromErrno(errno: number, detail?: string): AppError {
    let code: ErrorCode;
    let text: string;
    switch (errno) {
      case 13:   // EACCES
        code = ErrorCode.NET_PERMISSION; text = '无网络权限';
        break;
      case 101:  // ENETUNREACH
      case 113:  // EHOSTUNREACH
        code = ErrorCode.NET_UNREACHABLE; text = '网络不可达';
        break;
      case 110:  // ETIMEDOUT
        code = ErrorCode.NET_TIMEOUT; text = '连接超时';
        break;
      case 11:   // EAGAIN
        code = ErrorCode.NET_TIMEOUT; text = '资源暂不可用';
        break;
      case 111:  // ECONNREFUSED
        code = ErrorCode.NET_UNREACHABLE; text = '连接被拒绝';
        break;
      case 104:  // ECONNRESET
      case 32:   // EPIPE
        code = ErrorCode.NET_CLOSED; text = '连接已断开';
        break;
      default:
        code = ErrorCode.NET_IO; text = 'socket IO 错误';
        break;
    }
    const message = detail !== undefined && detail !== ''
      ? 'errno=' + errno + ' ' + text + ' — ' + detail
      : 'errno=' + errno + ' ' + text;
    return new AppError(code, ErrorOrigin.SOCKET, message);
  }

  // ---- Asset Kit BusinessError（storage/CredentialVault 包装用）----
  // code 由调用方按业务语义给（STORE_ASSET_PUT / STORE_ASSET_GET / STORE_ASSET_REMOVE）。
  static fromAsset(code: ErrorCode, e: Error): AppError {
    return new AppError(code, ErrorOrigin.ASSET, 'Asset Kit: ' + e.message, undefined, e);
  }

  // ---- HUKS BusinessError（storage/KeyStore 与签名桥包装用）----
  // code 由调用方按业务语义给（STORE_HUKS_* 或 AUTH_SIGN_FAILED）。
  static fromHuks(code: ErrorCode, e: Error): AppError {
    return new AppError(code, ErrorOrigin.HUKS, 'HUKS: ' + e.message, undefined, e);
  }

  // ---- 解析 M4 现状的 native Promise reject 字符串 ----
  // SshSession.cpp 两种格式：
  //   "op: errno=N (strerror)" → socket 折射
  //   "op: <libssh2 message>"  → libssh2 域（暂无码值，兜底 SSH_INTERNAL）
  static parseNativeReject(message: string): AppError {
    const match = message.match(/errno=(\d+)/);
    if (match !== null) {
      return AppError.fromErrno(Number(match[1]), message);
    }
    return new AppError(ErrorCode.SSH_INTERNAL, ErrorOrigin.LIBSSH2, message);
  }
}
