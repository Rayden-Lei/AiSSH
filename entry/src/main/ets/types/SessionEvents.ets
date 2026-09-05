// native 事件总线的 TS 侧视图（架构文档 §2 全局 TSFN / §3 SessionManager 分发）。
// NativeEvent 的契约唯一定义在 cpp/types/libsshnapi/Index.d.ts —— 本文件只引用转译
// （类型别名 + 窄化视图），不重复声明字段；若 .d.ts 变更，此处随动即可。
// SessionManager 订阅全局 addEventListener 后按 sessionId 分发，把 NativeEvent
// 转成下列窄化事件交给 per-Session 的 emitter / ViewModel。

import type { NativeEvent } from 'libsshnapi.so';

// native 事件载荷的转译别名（引用 .d.ts 契约，编译期擦除，无运行时依赖）。
export type NativeSshEvent = NativeEvent;

// 通道入站数据（kind = 'data'）。data 为 UTF-8 未解码的原始字节。
export class ChannelDataEvent {
  sessionId: number = -1;
  channelId: number = -1;
  data: ArrayBuffer = new ArrayBuffer(0);
}

// 通道 EOF（kind = 'eof'）：对端不会再发数据，通道仍可写。
export class ChannelEofEvent {
  sessionId: number = -1;
  channelId: number = -1;
}

// 通道关闭（kind = 'closed'）。exitCode = -1 表示 native 未提供（exec 之外无退出码）。
export class ChannelClosedEvent {
  sessionId: number = -1;
  channelId: number = -1;
  exitCode: number = -1;
}

// 会话级错误（kind = 'error'）。errorCode = 0 表示 native 未提供码值，
// 只有 message 可用（M4 现状；native 补码值后走 AppError.fromLibssh2/fromErrno）。
export class SessionErrorEvent {
  sessionId: number = -1;
  errorCode: number = 0;
  message: string = '';
}

// ---- 类型守卫：SessionManager 分发 switch 用，避免重复比较字符串字面量 ----

export function isChannelData(e: NativeSshEvent): boolean {
  return e.kind === 'data';
}

export function isChannelEof(e: NativeSshEvent): boolean {
  return e.kind === 'eof';
}

export function isChannelClosed(e: NativeSshEvent): boolean {
  return e.kind === 'closed';
}

export function isSessionError(e: NativeSshEvent): boolean {
  return e.kind === 'error';
}
