// SessionStateMachine 纯函数本地单测（架构文档 §9 测试表 M6 行）。
// t11（M6-11）交付。状态机零依赖（无 @ohos import），可在本地 test 树脱机跑。
// 用例分五类，负向为主：①正向主链；②错误路径；③断连/重连；
// ④非法迁移防御（未定义组合保持原态——实现的防御约定）；⑤TOFU 拒绝/变更。
// 约定对照：transition(state, event) 对未定义组合返回原 state（不抛错、不迁移），
// 迟到/乱序事件不应打崩状态机；终态 Closed 仅接受 Connect 复用。

import { describe, it, expect } from '@ohos/hypium';
import {
  SessionState, SessionEvent, transition
} from '../main/ets/core/ssh/SessionStateMachine';

// 沿事件链走：对 (start, events) 依次喂给 transition，返回终态。
// 测试意图读法：walk(Idle, [Connect, ConnectOk]) === VerifyingHostKey。
function walk(start: SessionState, events: SessionEvent[]): SessionState {
  let s = start;
  for (const e of events) {
    s = transition(s, e);
  }
  return s;
}

export default function sessionStateMachineTest() {
  describe('SessionStateMachineTest', () => {

    // ---- ① 正向主链：Idle → Connecting → VerifyingHostKey → Authenticating → Ready ----
    it('mainPath_idle_to_ready', 0, () => {
      // 单步迁移（每一步都独立断言，失败时可定位到具体边）
      expect(transition(SessionState.Idle, SessionEvent.Connect)).assertEqual(SessionState.Connecting);
      expect(transition(SessionState.Connecting, SessionEvent.ConnectOk)).assertEqual(SessionState.VerifyingHostKey);
      expect(transition(SessionState.VerifyingHostKey, SessionEvent.HostKeyAccepted)).assertEqual(SessionState.Authenticating);
      expect(transition(SessionState.Authenticating, SessionEvent.AuthOk)).assertEqual(SessionState.Ready);
      // 整链走通
      expect(walk(SessionState.Idle, [
        SessionEvent.Connect, SessionEvent.ConnectOk,
        SessionEvent.HostKeyAccepted, SessionEvent.AuthOk
      ])).assertEqual(SessionState.Ready);
    });

    it('mainPath_shell_and_channel_events_stay_ready', 0, () => {
      // Ready 后的通道级事件（shell 成功/数据/EOF/关闭）都不改变会话级状态
      const ready = walk(SessionState.Idle, [
        SessionEvent.Connect, SessionEvent.ConnectOk,
        SessionEvent.HostKeyAccepted, SessionEvent.AuthOk
      ]);
      for (const e of [
        SessionEvent.ShellOk, SessionEvent.ChannelData,
        SessionEvent.ChannelEof, SessionEvent.ChannelClosed
      ]) {
        expect(transition(ready, e)).assertEqual(SessionState.Ready);
      }
    });

    // ---- ② 错误路径 ----
    it('errorPath_connect_fail_goes_closed', 0, () => {
      // TCP/KEX 失败：M6 不自动重试，直接终态 Closed
      expect(transition(SessionState.Connecting, SessionEvent.ConnectFail))
        .assertEqual(SessionState.Closed);
    });

    it('errorPath_auth_fail_goes_closing_then_closed', 0, () => {
      // 认证失败必须收尾断开（Closing），native 断开后到终态 Closed
      expect(transition(SessionState.Authenticating, SessionEvent.AuthFail))
        .assertEqual(SessionState.Closing);
      expect(transition(SessionState.Closing, SessionEvent.Disconnected))
        .assertEqual(SessionState.Closed);
      expect(walk(SessionState.Authenticating, [SessionEvent.AuthFail, SessionEvent.Disconnected]))
        .assertEqual(SessionState.Closed);
    });

    it('errorPath_shell_fail_goes_closing', 0, () => {
      // M6 单 shell 语义：shell 开不出来即失败收尾
      expect(transition(SessionState.Ready, SessionEvent.ShellFail))
        .assertEqual(SessionState.Closing);
    });

    it('errorPath_session_error_in_connecting_goes_closed', 0, () => {
      // 连接阶段的会话级错误：直接终态（连接尚未建立，无需收尾往返）
      expect(transition(SessionState.Connecting, SessionEvent.SessionError))
        .assertEqual(SessionState.Closed);
      expect(transition(SessionState.Connecting, SessionEvent.Disconnected))
        .assertEqual(SessionState.Closed);
    });

    it('errorPath_session_error_after_ready_goes_reconnecting', 0, () => {
      // 已就绪后的意外断线：进入待重连而非终态（区别于连接阶段）
      expect(transition(SessionState.Ready, SessionEvent.Disconnected))
        .assertEqual(SessionState.Reconnecting);
      expect(transition(SessionState.Ready, SessionEvent.SessionError))
        .assertEqual(SessionState.Reconnecting);
    });

    // ---- ③ 断连与重连路径 ----
    it('reconnect_ready_to_reconnecting_back_to_ready', 0, () => {
      // 断线 → Retry 重走全链 → Ready（整链回归）
      const again = walk(SessionState.Reconnecting, [
        SessionEvent.Retry, SessionEvent.Connect, SessionEvent.ConnectOk,
        SessionEvent.HostKeyAccepted, SessionEvent.AuthOk
      ]);
      expect(again).assertEqual(SessionState.Ready);
    });

    it('reconnect_give_up_goes_closed', 0, () => {
      expect(transition(SessionState.Reconnecting, SessionEvent.GiveUp))
        .assertEqual(SessionState.Closed);
    });

    it('reconnect_user_disconnect_goes_closing', 0, () => {
      // 待重连态用户主动断开：走收尾而非 GiveUp
      expect(transition(SessionState.Reconnecting, SessionEvent.Disconnect))
        .assertEqual(SessionState.Closing);
    });

    it('reconnect_repeated_errors_stay_reconnecting', 0, () => {
      // 重连等待期内的重复错误不改变待重连语义
      expect(transition(SessionState.Reconnecting, SessionEvent.SessionError))
        .assertEqual(SessionState.Reconnecting);
      expect(transition(SessionState.Reconnecting, SessionEvent.Disconnected))
        .assertEqual(SessionState.Reconnecting);
    });

    it('closed_can_reconnect_via_connect', 0, () => {
      // 终态允许复用：Closed + Connect → Connecting（manager 通常新建，但约定允许）
      expect(transition(SessionState.Closed, SessionEvent.Connect))
        .assertEqual(SessionState.Connecting);
    });

    // ---- ④ 非法迁移防御：未定义组合一律保持原态 ----
    it('defense_idle_ignores_everything_except_connect', 0, () => {
      // Idle 上除 Connect 外的一切事件（含成功类事件乱序到达）都不应动状态
      for (const e of [
        SessionEvent.ConnectOk, SessionEvent.ConnectFail, SessionEvent.HostKeyAccepted,
        SessionEvent.AuthOk, SessionEvent.ChannelData, SessionEvent.Disconnected,
        SessionEvent.Retry, SessionEvent.GiveUp, SessionEvent.Disconnect
      ]) {
        expect(transition(SessionState.Idle, e)).assertEqual(SessionState.Idle);
      }
    });

    it('defense_ready_ignores_stale_lifecycle_events', 0, () => {
      // Ready 上迟到的生命周期事件（ConnectOk/AuthOk 是更早阶段的回声）保持原态
      for (const e of [SessionEvent.ConnectOk, SessionEvent.AuthOk, SessionEvent.Retry]) {
        expect(transition(SessionState.Ready, e)).assertEqual(SessionState.Ready);
      }
    });

    it('defense_closing_ignores_channel_events', 0, () => {
      // 收尾中通道级事件无意义，忽略；且 Closing 只经 Disconnected/SessionError 到 Closed
      for (const e of [
        SessionEvent.ChannelData, SessionEvent.ChannelEof, SessionEvent.ChannelClosed,
        SessionEvent.ShellOk, SessionEvent.AuthOk
      ]) {
        expect(transition(SessionState.Closing, e)).assertEqual(SessionState.Closing);
      }
      expect(transition(SessionState.Closing, SessionEvent.SessionError))
        .assertEqual(SessionState.Closed);
    });

    it('defense_closed_is_terminal_except_connect', 0, () => {
      // 终态吸收一切事件（迟到事件自然忽略），仅 Connect 可复用
      for (const e of [
        SessionEvent.ChannelData, SessionEvent.Disconnected, SessionEvent.SessionError,
        SessionEvent.AuthFail, SessionEvent.HostKeyRejected, SessionEvent.GiveUp
      ]) {
        expect(transition(SessionState.Closed, e)).assertEqual(SessionState.Closed);
      }
    });

    // ---- ⑤ TOFU 拒绝 / 指纹变更 ----
    it('tofu_reject_goes_closing', 0, () => {
      // 用户拒绝首见指纹：阻断收尾（不静默放行、不留在验证态）
      expect(transition(SessionState.VerifyingHostKey, SessionEvent.HostKeyRejected))
        .assertEqual(SessionState.Closing);
    });

    it('tofu_changed_key_goes_closing', 0, () => {
      // 指纹变更：同样阻断收尾
      expect(transition(SessionState.VerifyingHostKey, SessionEvent.HostKeyChanged))
        .assertEqual(SessionState.Closing);
    });

    it('tofu_reject_full_chain_to_closed', 0, () => {
      // 整链：连接成功 → 拒绝指纹 → 收尾 → 终态
      expect(walk(SessionState.Idle, [
        SessionEvent.Connect, SessionEvent.ConnectOk, SessionEvent.HostKeyRejected,
        SessionEvent.Disconnected
      ])).assertEqual(SessionState.Closed);
    });

    it('tofu_verifying_disconnected_goes_closing', 0, () => {
      // 验证阶段对端断开：走收尾（半开会话必须清理）
      expect(transition(SessionState.VerifyingHostKey, SessionEvent.Disconnected))
        .assertEqual(SessionState.Closing);
    });
  });
}
