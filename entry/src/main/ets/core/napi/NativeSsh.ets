import nativeSsh from 'libsshnapi.so';
import type { NativeEvent } from 'libsshnapi.so';
import { hilog } from '@kit.PerformanceAnalysisKit';

// 原生模块原样转发（既有调用方：Index.ets / TerminalView.ets 不受影响）。
// 公钥认证请勿用 nativeSsh.sshAuthPublicKey（raw requestId 形态），
// 使用下方导出的 signer 形态包装：native 只做 requestId 往返（架构文档 §2），
// signer 回调由本层桥接到全局 'sign' 事件。
export default nativeSsh;

const DOMAIN = 0x0100;
const TAG = 'AISSH_NAPI';

/** 公钥认证协商出的签名算法（native 经 'sign' 事件回抛）。 */
export type SignAlgo = 'ssh-ed25519' | 'rsa-sha2-256' | 'rsa-sha2-512' | 'ssh-rsa';

/**
 * 签名回调：data 为待签负载（session_id || USERAUTH_REQUEST 报文），
 * algo 为协商出的签名算法。实现方用 HUKS 以对应摘要完成签名并返回
 * 裸签名字节 —— 不要包 SSH string/算法名外壳，libssh2 会自行包装。
 */
export type PublicKeySigner = (data: ArrayBuffer, algo: SignAlgo | string) => Promise<ArrayBuffer>;

// —— 签名桥模块状态：requestId -> 挂起的 signer ——
let nextRequestId = 1;
let bridgeListenerId = -1;
const pendingSigners = new Map<number, PublicKeySigner>();

function logBridgeIssue(msg: string, err: Object | undefined): void {
  const detail = err instanceof Error ? err.message : `${err}`;
  hilog.error(DOMAIN, TAG, 'sign bridge %{public}s: %{public}s', msg, detail);
}

function submitSignature(sessionId: number, requestId: number, sig: ArrayBuffer | null): void {
  nativeSsh.sshSubmitSignature(sessionId, requestId, sig).catch((e: Error): void => {
    // 合法路径：认证已超时/结束后迟到的回传会被 native 安全拒绝，仅记录。
    logBridgeIssue(`submit #${requestId} rejected`, e);
  });
}

function onBridgeEvent(e: NativeEvent): void {
  if (e.kind !== 'sign') {
    return;
  }
  const requestId = e.requestId;
  if (requestId === undefined) {
    return;
  }
  const signer = pendingSigners.get(requestId);
  if (signer === undefined) {
    // 未知/过期请求：回 null 让等待方（若有）尽快失败。
    submitSignature(e.sessionId, requestId, null);
    return;
  }
  const data = e.data;
  if (data === undefined) {
    logBridgeIssue(`sign event #${requestId} without payload`, undefined);
    submitSignature(e.sessionId, requestId, null);
    return;
  }
  const algo: string = e.algo !== undefined ? e.algo : '';
  let signed: Promise<ArrayBuffer>;
  try {
    signed = signer(data, algo);
  } catch (err) {
    logBridgeIssue(`signer #${requestId} threw`, err as Error);
    submitSignature(e.sessionId, requestId, null);
    return;
  }
  signed.then((sig: ArrayBuffer): void => {
    submitSignature(e.sessionId, requestId, sig);
  }).catch((err: Error): void => {
    logBridgeIssue(`signer #${requestId} rejected`, err);
    submitSignature(e.sessionId, requestId, null);
  });
}

function ensureBridgeListener(): void {
  if (bridgeListenerId >= 0) {
    return;
  }
  bridgeListenerId = nativeSsh.addEventListener(onBridgeEvent);
}

/**
 * 公钥认证（私钥永不出 HUKS 的签名桥）。
 *
 * 流程：native 先用无签名试探换取服务器待签负载，经全局事件总线抛出
 * 'sign' 事件（requestId/algo/data）；本包装调用 signer 完成 HUKS 签名后经
 * sshSubmitSignature 回传，native 带签名重试完成认证。
 * 签名回传超时 15s；断连时认证 Promise 会被拒绝。
 */
export function sshAuthPublicKey(session: number, user: string, publicKeyOpenSsh: string,
  signer: PublicKeySigner): Promise<void> {
  ensureBridgeListener();
  const requestId = nextRequestId++;
  pendingSigners.set(requestId, signer);
  const cleanup = (): void => {
    pendingSigners.delete(requestId);
  };
  return nativeSsh.sshAuthPublicKey(session, user, publicKeyOpenSsh, requestId).then(
    (): void => {
      cleanup();
    },
    (err: Error): void => {
      cleanup();
      throw err;
    });
}
