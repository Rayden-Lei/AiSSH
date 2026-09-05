// 主机档案（M6 持久化层核心 DTO，对应架构文档 §5 存储分配表的 hosts.v1 行）。
// §5 要求 hosts.v1 覆盖 Host / Port / User / TerminalType / keepAlive 全部列，
// 连接与列表展示还需要：id（主键）、alias（显示名）、authMethod + credentialRef
// （重连时凭据选择）、lastConnectedAt（列表排序）。
// 序列化约定：JSON 的 key 一律用字符串字面量显式写出，值经 JSON.stringify 落
// preferences —— release 属性名混淆不影响字符串字面量 key，hosts.v1 数据跨版本稳定。

import { AppError, ErrorOrigin } from '../core/errors/AppError';
import { ErrorCode } from '../core/errors/ErrorCode';

// 认证方式。password：密码存 Asset Kit（alias = pwd.<hostId>）；
// publickey：密钥条目引用 credentialRef（HUKS key.<ref> + Asset pub.<ref>）。
export type AuthMethod = 'password' | 'publickey';

export class Host {
  id: string = '';                         // 主键（uuid，由 HostRepository 生成）
  alias: string = '';                      // 显示别名；为空时 UI 以 host:port 呈现
  host: string = '';                       // 主机名或 IP
  port: number = 22;                       // 1..65535
  user: string = '';                       // 登录用户名
  terminalType: string = 'xterm-256color'; // TERM 值（openShell 传入）
  keepAliveSec: number = 60;               // keep-alive 间隔秒（§3：前台 60s / 后台 30s）
  authMethod: AuthMethod = 'password';     // 认证方式
  credentialRef: string = '';              // publickey 时指向 Credential.id；password 时为空
  lastConnectedAt: number = 0;             // 最近一次连接成功时间（epoch ms）；从未连过为 0

  // authMethod 合法值校验（fromJson 与 EditHost 表单共用）。
  static isValidAuthMethod(v: string): boolean {
    return v === 'password' || v === 'publickey';
  }

  // 序列化为 JSON 字符串（HostRepository 存 preferences:hosts.v1）。
  toJson(): string {
    const obj: Record<string, Object> = {
      'id': this.id,
      'alias': this.alias,
      'host': this.host,
      'port': this.port,
      'user': this.user,
      'terminalType': this.terminalType,
      'keepAliveSec': this.keepAliveSec,
      'authMethod': this.authMethod,
      'credentialRef': this.credentialRef,
      'lastConnectedAt': this.lastConnectedAt
    };
    return JSON.stringify(obj);
  }

  // 反序列化。数据形状损坏（缺必填字段 / 端口越界 / authMethod 非法）时抛
  // STORE_INVALID_DATA，不静默吞错、不返回半初始化对象。
  // 只做形状校验；业务完整性（publickey 须有非空 credentialRef）由连接流程
  // 校验（缺失时折射 AUTH_KEY_NOT_FOUND），避免单条坏数据炸掉整个列表加载。
  static fromJson(raw: string): Host {
    let obj: Record<string, Object>;
    try {
      obj = JSON.parse(raw) as Record<string, Object>;
    } catch (e) {
      const cause = e instanceof Error ? e : undefined;
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'Host JSON 解析失败', false, cause);
    }

    const h = new Host();
    h.id = String(obj['id'] ?? '');
    h.alias = String(obj['alias'] ?? '');
    h.host = String(obj['host'] ?? '');
    h.user = String(obj['user'] ?? '');
    h.terminalType = String(obj['terminalType'] ?? 'xterm-256color');
    h.credentialRef = String(obj['credentialRef'] ?? '');
    // authMethod 是联合字面量类型：先取 string、校验合法后再收窄赋值。
    const authMethod = String(obj['authMethod'] ?? 'password');

    const port = Number(obj['port'] ?? 22);
    const keepAlive = Number(obj['keepAliveSec'] ?? 60);
    const lastConnected = Number(obj['lastConnectedAt'] ?? 0);

    if (h.id === '' || h.host === '' || h.user === '') {
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'Host 缺少必填字段（id/host/user）');
    }
    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'Host.port 非法: ' + String(obj['port']));
    }
    if (!Host.isValidAuthMethod(authMethod)) {
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'Host.authMethod 非法: ' + authMethod);
    }
    h.authMethod = authMethod as AuthMethod;
    if (!Number.isFinite(keepAlive) || keepAlive < 0) {
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'Host.keepAliveSec 非法: ' + String(obj['keepAliveSec']));
    }
    if (h.terminalType === '') {
      h.terminalType = 'xterm-256color';
    }

    h.port = port;
    h.keepAliveSec = keepAlive;
    h.lastConnectedAt = Number.isFinite(lastConnected) && lastConnected > 0 ? lastConnected : 0;
    return h;
  }
}
