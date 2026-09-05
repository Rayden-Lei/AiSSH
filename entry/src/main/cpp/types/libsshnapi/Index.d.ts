// --- M1/M2 probes ---
export const pingNative: (input: string) => string;
export const tcpEcho: (host: string, port: number, payload: ArrayBuffer) => Promise<ArrayBuffer>;

// --- M3/M4 SSH session API (per-session WorkerThread + global TSFN event bus) ---

export interface HostKeyInfo {
  type: string;
  sha256Base64: string;
  raw: ArrayBuffer;
}

export interface ConnectResult {
  session: number;
  hostKey: HostKeyInfo;
}

export interface ExecResult {
  output: ArrayBuffer;
  exitCode: number;
}

export interface OpenShellResult {
  channelId: number;
}

// Per-session one-shot ops.
export const sshConnect:      (host: string, port: number) => Promise<ConnectResult>;
export const sshAuthPassword: (session: number, user: string, password: string) => Promise<void>;
export const sshExec:         (session: number, cmd: string) => Promise<ExecResult>;
export const sshDisconnect:   (session: number) => Promise<void>;

// --- M6 public key auth: native↔JS signature bridge (private key stays in HUKS) ---
// Raw bridge API. The JS wrapper in core/napi/NativeSsh.ets mints `requestId`, 
// holds the signer callback, and answers the 'sign' event (see NativeEvent) via
// sshSubmitSignature. Do NOT call these directly from app code — use the 
// signer-shaped sshAuthPublicKey exported by core/napi/NativeSsh.ets instead.
export const sshAuthPublicKey: (session: number, user: string, publicKeyOpenSsh: string,
                                requestId: number) => Promise<void>;
// `signature` is the raw signature produced by the JS signer (HUKS), or null
// when the signer failed. Unknown/stale requestIds are rejected.
export const sshSubmitSignature: (session: number, requestId: number,
                                 signature: ArrayBuffer | null) => Promise<void>;

// Shell channel (streams data via addEventListener).
export const sshOpenShell:    (session: number, term: string, cols: number, rows: number) => Promise<OpenShellResult>;
export const sshChannelWrite: (session: number, channelId: number, data: ArrayBuffer) => Promise<number>;
export const sshResizePty:    (session: number, channelId: number, cols: number, rows: number) => Promise<void>;
export const sshChannelClose: (session: number, channelId: number) => Promise<void>;

// Global event bus. One TSFN serves all sessions; JS dispatches by sessionId/channelId.
export interface NativeEvent {
  sessionId: number;
  kind: 'data' | 'eof' | 'closed' | 'error' | 'sign';
  channelId?: number;
  data?: ArrayBuffer;     // kind: 'data' (channel bytes) | 'sign' (payload to sign)
  exitCode?: number;      // kind: 'closed'
  errorCode?: number;     // kind: 'error'
  message?: string;       // kind: 'error'
  requestId?: number;     // kind: 'sign' — echo to sshSubmitSignature
  algo?: string;          // kind: 'sign' — negotiated signature algorithm:
                          //   'ssh-ed25519' | 'rsa-sha2-256' | 'rsa-sha2-512' | 'ssh-rsa'
}

export const addEventListener:    (listener: (e: NativeEvent) => void) => number;
export const removeEventListener: (id: number) => void;
