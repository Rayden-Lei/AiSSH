// 会话纯函数状态机（架构文档 §3）：(state, event) => state，无任何副作用
// （不碰 Date/日志/IO），可在本地单测（entry/src/test）直接覆盖转换表。
// t3（M6-3）交付。
//
// 状态：
//   Idle            初始（或复用前的空位）
//   Connecting      已发起 TCP/KEX（native sshConnect 进行中）
//   VerifyingHostKey TOFU 指纹验证中（含等待用户确认首见/变更）
//   Authenticating  认证中（M6 仅密码；公钥待 M6-5）
//   Ready           认证完成，通道可用（shell 已开或可开）
//   Closing         正在收尾（native disconnect 进行中）
//   Closed          终态之一（彻底结束，不自动恢复）
//   Reconnecting    意外断线后的待重连态（M6 只置态不自动重试，M7 定策略）
//
// 事件（native promise 结果、TOFU 决议、通道事件、主动操作）：
//   Connect / ConnectOk / ConnectFail
//   HostKeyAccepted（首见已确认或指纹匹配）/ HostKeyRejected（用户拒绝首见）
//   HostKeyChanged（指纹变更，阻断）/ AuthOk / AuthFail
//   ShellOk / ShellFail / ChannelData / ChannelEof / ChannelClosed
//   SessionError（native 会话级错误事件）/ Disconnect（主动断开）
//   Disconnected（native 上报已断开）/ Retry / GiveUp
//
// 未列出的 (state, event) 组合一律保持原状态（防御式：native 事件乱序或迟到
// 不应把状态机打崩；迟到事件落在终态 Closed 上即自然忽略）。

export enum SessionState {
  Idle = 'Idle',
  Connecting = 'Connecting',
  VerifyingHostKey = 'VerifyingHostKey',
  Authenticating = 'Authenticating',
  Ready = 'Ready',
  Closing = 'Closing',
  Closed = 'Closed',
  Reconnecting = 'Reconnecting'
}

export enum SessionEvent {
  Connect = 'Connect',
  ConnectOk = 'ConnectOk',
  ConnectFail = 'ConnectFail',
  HostKeyAccepted = 'HostKeyAccepted',
  HostKeyRejected = 'HostKeyRejected',
  HostKeyChanged = 'HostKeyChanged',
  AuthOk = 'AuthOk',
  AuthFail = 'AuthFail',
  ShellOk = 'ShellOk',
  ShellFail = 'ShellFail',
  ChannelData = 'ChannelData',
  ChannelEof = 'ChannelEof',
  ChannelClosed = 'ChannelClosed',
  SessionError = 'SessionError',
  Disconnect = 'Disconnect',
  Disconnected = 'Disconnected',
  Retry = 'Retry',
  GiveUp = 'GiveUp'
}

// 纯函数转换表。default 分支"保持原状态"是刻意的：见文件头注释。
export function transition(state: SessionState, event: SessionEvent): SessionState {
  switch (state) {
    case SessionState.Idle:
      if (event === SessionEvent.Connect) {
        return SessionState.Connecting;
      }
      return state;

    case SessionState.Connecting:
      switch (event) {
        case SessionEvent.ConnectOk:
          return SessionState.VerifyingHostKey;
        case SessionEvent.ConnectFail:
          return SessionState.Closed;       // M6 不自动重试，直接终态
        case SessionEvent.Disconnect:
          return SessionState.Closing;
        case SessionEvent.Disconnected:
        case SessionEvent.SessionError:
          return SessionState.Closed;
        default:
          return state;
      }

    case SessionState.VerifyingHostKey:
      switch (event) {
        case SessionEvent.HostKeyAccepted:
          return SessionState.Authenticating;
        case SessionEvent.HostKeyRejected:  // 用户拒绝首见：阻断，收尾断开
        case SessionEvent.HostKeyChanged:   // 指纹变更：阻断，收尾断开
        case SessionEvent.AuthFail:         // 防御：验证器异常路径
          return SessionState.Closing;
        case SessionEvent.Disconnect:
          return SessionState.Closing;
        case SessionEvent.Disconnected:
        case SessionEvent.SessionError:
          return SessionState.Closing;
        default:
          return state;
      }

    case SessionState.Authenticating:
      switch (event) {
        case SessionEvent.AuthOk:
          return SessionState.Ready;
        case SessionEvent.AuthFail:
          return SessionState.Closing;      // 认证失败必须收尾断开，不留半开会话
        case SessionEvent.Disconnect:
        case SessionEvent.Disconnected:
        case SessionEvent.SessionError:
          return SessionState.Closing;
        default:
          return state;
      }

    case SessionState.Ready:
      switch (event) {
        case SessionEvent.ShellOk:          // 幂等：认证完成即 Ready，shell 属通道级
        case SessionEvent.ChannelData:
        case SessionEvent.ChannelEof:
        case SessionEvent.ChannelClosed:
          return SessionState.Ready;
        case SessionEvent.ShellFail:        // M6 单 shell 语义：shell 开不出来即失败收尾
          return SessionState.Closing;
        case SessionEvent.Disconnected:     // 意外断线 → 待重连（M7 定自动重试策略）
        case SessionEvent.SessionError:
          return SessionState.Reconnecting;
        case SessionEvent.Disconnect:
          return SessionState.Closing;
        default:
          return state;
      }

    case SessionState.Closing:
      switch (event) {
        case SessionEvent.Disconnected:     // native disconnect 完成
        case SessionEvent.SessionError:
          return SessionState.Closed;
        default:
          return state;                     // 通道级事件在收尾中无意义，忽略
      }

    case SessionState.Reconnecting:
      switch (event) {
        case SessionEvent.Retry:
          return SessionState.Connecting;
        case SessionEvent.GiveUp:           // 用户/策略放弃重连
          return SessionState.Closed;
        case SessionEvent.Disconnected:
        case SessionEvent.SessionError:
          return SessionState.Reconnecting; // 重连等待期内的重复错误不改变待重连语义
        case SessionEvent.Disconnect:
          return SessionState.Closing;      // 用户在待重连态主动断开
        default:
          return state;
      }

    case SessionState.Closed:
      if (event === SessionEvent.Connect) {
        return SessionState.Connecting;     // 允许复用同一 Session 对象重连（manager 通常新建）
      }
      return state;

    default:
      return state;
  }
}
