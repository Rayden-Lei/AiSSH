// 凭据引用与密钥条目元数据（架构文档 §5 Asset Kit / HUKS 分工）。
// 三类落点与别名规则（存储分配表）：
//   SSH 密码        Asset Kit  pwd.<hostId>          —— 需要明文取出
//   私钥            HUKS       key.<credentialRef>   —— non-extractable，签名不出 HUKS
//   公钥 + comment  Asset Kit  pub.<credentialRef>
// 密码没有独立实体（别名由 hostId 推导，见 pwdAlias），本文件只定义公钥密钥条目
// 的内存视图：KeyManager 页列出、EditHost 选择、sshAuthPublicKey 使用。

import { AppError, ErrorOrigin } from '../core/errors/AppError';
import { ErrorCode } from '../core/errors/ErrorCode';

// 密钥类型。ed25519 为默认首选（生成快）；rsa-3072 可选（HuksProbe 已验证两者）。
export type KeyType = 'ed25519' | 'rsa-2048' | 'rsa-3072';

// 签名算法标识，与 NAPI sshAuthPublicKey 的 signer 回调参数（§2）完全对齐。
export type SignAlgo = 'ssh-ed25519' | 'rsa-sha2-256' | 'rsa-sha2-512';

// Asset / HUKS 别名前缀（存储分配表约定，storage 层与 KeyStore 共用）。
export const PWD_ALIAS_PREFIX = 'pwd.';
export const KEY_ALIAS_PREFIX = 'key.';
export const PUB_ALIAS_PREFIX = 'pub.';

// 密码条目的 Asset 别名：pwd.<hostId>。
export function pwdAlias(hostId: string): string {
  return PWD_ALIAS_PREFIX + hostId;
}

// HUKS 私钥别名：key.<credentialRef>。
export function keyAlias(credentialRef: string): string {
  return KEY_ALIAS_PREFIX + credentialRef;
}

// Asset 公钥条目别名：pub.<credentialRef>。
export function pubAlias(credentialRef: string): string {
  return PUB_ALIAS_PREFIX + credentialRef;
}

// 密钥类型 → 签名算法。RSA 统一走 rsa-sha2-512（服务器端普遍接受且强度更高）。
export function signAlgoForKeyType(keyType: KeyType): SignAlgo {
  switch (keyType) {
    case 'ed25519':
      return 'ssh-ed25519';
    case 'rsa-2048':
    case 'rsa-3072':
      return 'rsa-sha2-512';
    default:
      return 'ssh-ed25519';
  }
}

// keyType 合法值校验。
export function isValidKeyType(v: string): boolean {
  return v === 'ed25519' || v === 'rsa-2048' || v === 'rsa-3072';
}

// 公钥密钥条目（内存视图，不含任何 secret）。
// publicKeyOpenSsh / comment 落 Asset（pub.<id>）；id 与 keyType 展示元数据。
export class Credential {
  id: string = '';                 // 即 Host.credentialRef 指向的标识（uuid）
  keyType: KeyType = 'ed25519';    // 密钥类型
  comment: string = '';            // OpenSSH 公钥行尾 comment（非 secret）
  createdAt: number = 0;           // 创建时间（epoch ms）
  publicKeyOpenSsh: string = '';   // OpenSSH 格式公钥单行（算法 base64 comment）
  fingerprintSha256: string = '';  // SHA-256 指纹（base64，KeyManager 列表展示）

  // 序列化为 JSON 字符串（备份 / 导出 / 内存缓存用；落盘主路径在 Asset pub 条目）。
  toJson(): string {
    const obj: Record<string, Object> = {
      'id': this.id,
      'keyType': this.keyType,
      'comment': this.comment,
      'createdAt': this.createdAt,
      'publicKeyOpenSsh': this.publicKeyOpenSsh,
      'fingerprintSha256': this.fingerprintSha256
    };
    return JSON.stringify(obj);
  }

  // 反序列化。形状损坏抛 STORE_INVALID_DATA。
  static fromJson(raw: string): Credential {
    let obj: Record<string, Object>;
    try {
      obj = JSON.parse(raw) as Record<string, Object>;
    } catch (e) {
      const cause = e instanceof Error ? e : undefined;
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'Credential JSON 解析失败', false, cause);
    }

    const c = new Credential();
    c.id = String(obj['id'] ?? '');
    // keyType 是联合字面量类型：先取 string、校验合法后再收窄赋值。
    const keyType = String(obj['keyType'] ?? 'ed25519');
    c.comment = String(obj['comment'] ?? '');
    c.publicKeyOpenSsh = String(obj['publicKeyOpenSsh'] ?? '');
    c.fingerprintSha256 = String(obj['fingerprintSha256'] ?? '');
    const createdAt = Number(obj['createdAt'] ?? 0);

    if (c.id === '') {
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'Credential 缺少必填字段 id');
    }
    if (!isValidKeyType(keyType)) {
      throw new AppError(ErrorCode.STORE_INVALID_DATA, ErrorOrigin.APP,
        'Credential.keyType 非法: ' + keyType);
    }
    c.keyType = keyType as KeyType;

    c.createdAt = Number.isFinite(createdAt) && createdAt > 0 ? createdAt : 0;
    return c;
  }
}
