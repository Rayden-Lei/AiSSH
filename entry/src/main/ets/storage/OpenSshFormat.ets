// OpenSSH 公钥格式编解码（纯函数层，零 @ohos 依赖，可在本地 test 树脱机跑）。
// t5（M6-5）交付。职责：把 HUKS 导出的 X.509 SPKI DER 公钥转成 SSH 世界消费的
// 三种形态——
//   ① wire 公钥 blob（RFC 4253 §6.6：string 算法名 + 算法参数）
//   ② authorized_keys 单行 "<type> <base64> [comment]"（C++ SshSession.cpp
//      DecodeOpenSshPublicKey 的输入契约）
//   ③ ssh-keygen 风格指纹 base64(SHA256(wire blob)) 去 padding（摘要本体由
//      KeyStore 用 cryptoFramework 计算，本层只做 base64 装配）
// 背景事实（官方文档《密钥导出》《密钥导入介绍及算法规格》《HUKS 核心概念-
// 公钥材料格式》）：exportKeyItem 对 Ed25519 与 RSA 公钥统一返回 X.509 SPKI DER。
// Ed25519 SPKI = 12 字节固定前缀（RFC 8410，OID 1.3.101.112）+ 32 字节裸公钥，
// 共 44 字节；RSA SPKI 内层是 PKCS#1 RSAPublicKey ::= SEQUENCE { n, e }。
// 已知答案向量来自真实 ssh-keygen/openssl 密钥，见
// entry/src/test/OpenSshFormat.test.ets（宿主机 node 亦可复跑同一套断言）。

import { AppError } from '../core/errors/AppError';
import { ErrorCode } from '../core/errors/ErrorCode';

// ---- 基础字节工具 ----

// 纯 ASCII 字符串转字节（SSH 算法名 ssh-rsa/ssh-ed25519 全部是 ASCII；
// 不用 util.TextEncoder 是为了保持本文件零 @ohos 依赖、可在本地测试树运行）。
export function asciiBytes(s: string): Uint8Array {
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) {
    out[i] = s.charCodeAt(i) & 0xff;
  }
  return out;
}

export function concatBytes(chunks: Uint8Array[]): Uint8Array {
  let total = 0;
  for (let i = 0; i < chunks.length; i++) {
    total += chunks[i].length;
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (let i = 0; i < chunks.length; i++) {
    out.set(chunks[i], offset);
    offset += chunks[i].length;
  }
  return out;
}

// SSH string：u32 大端长度 + 载荷（RFC 4251 §5）。
export function sshString(bytes: Uint8Array): Uint8Array {
  const out = new Uint8Array(4 + bytes.length);
  out[0] = (bytes.length >>> 24) & 0xff;
  out[1] = (bytes.length >>> 16) & 0xff;
  out[2] = (bytes.length >>> 8) & 0xff;
  out[3] = bytes.length & 0xff;
  out.set(bytes, 4);
  return out;
}

// DER INTEGER 内容（有符号大端、带符号字节）→ SSH mpint（无符号大端最小表示，
// 首字节高位为 1 时补 0x00，零值为空串；RFC 4251 §5）。
// RSA 的 n：DER 是 [00,c0,...]（385 字节）→ mpint 也是 [00,c0,...]；
// e=65537：DER [01,00,01] → mpint [01,00,01]。
export function toMpi(bytes: Uint8Array): Uint8Array {
  let start = 0;
  while (start < bytes.length && bytes[start] === 0) {
    start++;
  }
  if (start === bytes.length) {
    return new Uint8Array(0); // 零值
  }
  const body = bytes.slice(start);
  if ((body[0] & 0x80) !== 0) {
    const out = new Uint8Array(body.length + 1);
    out[0] = 0;
    out.set(body, 1);
    return out;
  }
  return body;
}

// ---- base64 ----

const B64_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

// 标准 base64（带 padding）。C++ B64Decode 要求 padding，authorized_keys 行用它。
export function base64Encode(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const b0 = bytes[i];
    const b1 = i + 1 < bytes.length ? bytes[i + 1] : 0;
    const b2 = i + 2 < bytes.length ? bytes[i + 2] : 0;
    out += B64_ALPHABET.charAt(b0 >> 2);
    out += B64_ALPHABET.charAt(((b0 & 0x03) << 4) | (b1 >> 4));
    out += i + 1 < bytes.length ? B64_ALPHABET.charAt(((b1 & 0x0f) << 2) | (b2 >> 6)) : '=';
    out += i + 2 < bytes.length ? B64_ALPHABET.charAt(b2 & 0x3f) : '=';
  }
  return out;
}

// 去 padding 的 base64（ssh-keygen -l 指纹风格）。
export function base64EncodeNoPad(bytes: Uint8Array): string {
  const full = base64Encode(bytes);
  let end = full.length;
  while (end > 0 && full.charAt(end - 1) === '=') {
    end--;
  }
  return full.substring(0, end);
}

function b64Val(c: number): number {
  if (c >= 65 && c <= 90) {
    return c - 65;        // A-Z
  }
  if (c >= 97 && c <= 122) {
    return c - 97 + 26;   // a-z
  }
  if (c >= 48 && c <= 57) {
    return c - 48 + 52;   // 0-9
  }
  if (c === 43) {
    return 62;            // +
  }
  if (c === 47) {
    return 63;            // /
  }
  return -1;
}

// 严格 base64 解码（镜像 C++ B64Decode：长度须 4 倍数、padding 只能出现在末组、
// 无内嵌空白）。非法输入返回 null，不抛错——专供 checkOpenSshLine 防御式校验。
export function base64Decode(s: string): Uint8Array | null {
  if (s.length === 0 || s.length % 4 !== 0) {
    return null;
  }
  const groups = s.length / 4;
  const buf = new Uint8Array(groups * 3);
  let outLen = 0;
  for (let g = 0; g < groups; g++) {
    const i = g * 4;
    const c0 = s.charCodeAt(i);
    const c1 = s.charCodeAt(i + 1);
    const c2 = s.charCodeAt(i + 2);
    const c3 = s.charCodeAt(i + 3);
    const last = g === groups - 1;
    const v0 = b64Val(c0);
    const v1 = b64Val(c1);
    if (v0 < 0 || v1 < 0) {
      return null;
    }
    if (c2 === 61) { // '='
      if (!last || c3 !== 61) {
        return null;
      }
      const v = (v0 << 18) | (v1 << 12);
      buf[outLen++] = (v >> 16) & 0xff;
      return buf.slice(0, outLen);
    }
    const v2 = b64Val(c2);
    if (v2 < 0) {
      return null;
    }
    if (c3 === 61) { // '='
      if (!last) {
        return null;
      }
      const v = (v0 << 18) | (v1 << 12) | (v2 << 6);
      buf[outLen++] = (v >> 16) & 0xff;
      buf[outLen++] = (v >> 8) & 0xff;
      return buf.slice(0, outLen);
    }
    const v3 = b64Val(c3);
    if (v3 < 0) {
      return null;
    }
    const v = (v0 << 18) | (v1 << 12) | (v2 << 6) | v3;
    buf[outLen++] = (v >> 16) & 0xff;
    buf[outLen++] = (v >> 8) & 0xff;
    buf[outLen++] = v & 0xff;
  }
  return buf;
}

// ---- X.509 SPKI DER 解析 ----

// DER TLV（仅解析需要的三件东西：tag、内容区间、下一个元素位置）。
interface DerTlv {
  tag: number;          // DER tag（0x30 SEQUENCE / 0x03 BIT STRING / 0x02 INTEGER）
  contentStart: number; // 内容起始下标（绝对）
  contentLen: number;   // 内容字节数
  next: number;         // 整个 TLV 结束后的下一个下标（绝对）
}

// 读一个 DER TLV。pos..end 限定解析范围；短/长长度形式都支持（最长 4 字节长度）。
// 结构不完整返回 null。
function readTlv(d: Uint8Array, pos: number, end: number): DerTlv | null {
  if (pos + 2 > end) {
    return null;
  }
  const tag = d[pos];
  const first = d[pos + 1];
  let contentLen = 0;
  let contentStart = 0;
  if ((first & 0x80) === 0) {
    contentLen = first;
    contentStart = pos + 2;
  } else {
    const numLenBytes = first & 0x7f;
    if (numLenBytes === 0 || numLenBytes > 4 || pos + 2 + numLenBytes > end) {
      return null;
    }
    let v = 0;
    for (let i = 0; i < numLenBytes; i++) {
      v = v * 256 + d[pos + 2 + i];
    }
    contentLen = v;
    contentStart = pos + 2 + numLenBytes;
  }
  if (contentLen > end - contentStart) {
    return null;
  }
  const tlv: DerTlv = {
    tag: tag,
    contentStart: contentStart,
    contentLen: contentLen,
    next: contentStart + contentLen
  };
  return tlv;
}

// RSA 公钥（e / n 为 DER INTEGER 原始内容，可能带符号字节 0x00 头）。
export interface RsaPublicKey {
  e: Uint8Array;
  n: Uint8Array;
}

// rsaEncryption OID 1.2.840.113549.1.1.1 的 DER 编码（AlgorithmIdentifier 内容前缀）。
const RSA_OID_PREFIX: number[] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01];

// 解析 RSA SPKI DER → { e, n }。结构/长度/OID 任一不符抛 STORE_HUKS_EXPORT
// （语义：HUKS 导出的公钥不是预期的 SPKI 形状）。
export function parseRsaSpki(der: Uint8Array): RsaPublicKey {
  const bad = (why: string): AppError => AppError.app(ErrorCode.STORE_HUKS_EXPORT,
    'RSA SPKI DER 结构异常: ' + why);
  const outer = readTlv(der, 0, der.length);
  if (outer === null || outer.tag !== 0x30 || outer.next !== der.length) {
    throw bad('外层 SEQUENCE 不完整');
  }
  const alg = readTlv(der, outer.contentStart, outer.next);
  if (alg === null || alg.tag !== 0x30 || alg.contentLen < RSA_OID_PREFIX.length) {
    throw bad('AlgorithmIdentifier 缺失');
  }
  for (let i = 0; i < RSA_OID_PREFIX.length; i++) {
    if (der[alg.contentStart + i] !== RSA_OID_PREFIX[i]) {
      throw bad('非 rsaEncryption OID');
    }
  }
  const bitStr = readTlv(der, alg.next, outer.next);
  if (bitStr === null || bitStr.tag !== 0x03 || bitStr.contentLen < 1) {
    throw bad('subjectPublicKey BIT STRING 缺失');
  }
  if (der[bitStr.contentStart] !== 0x00) {
    throw bad('BIT STRING unused-bits 非 0');
  }
  const seq = readTlv(der, bitStr.contentStart + 1, bitStr.next);
  if (seq === null || seq.tag !== 0x30) {
    throw bad('RSAPublicKey SEQUENCE 缺失');
  }
  const nTlv = readTlv(der, seq.contentStart, seq.next);
  if (nTlv === null || nTlv.tag !== 0x02 || nTlv.contentLen === 0) {
    throw bad('模数 n INTEGER 缺失');
  }
  const eTlv = readTlv(der, nTlv.next, seq.next);
  if (eTlv === null || eTlv.tag !== 0x02 || eTlv.contentLen === 0) {
    throw bad('指数 e INTEGER 缺失');
  }
  if (eTlv.next !== seq.next) {
    throw bad('RSAPublicKey 含尾随数据');
  }
  const key: RsaPublicKey = {
    e: der.slice(eTlv.contentStart, eTlv.contentStart + eTlv.contentLen),
    n: der.slice(nTlv.contentStart, nTlv.contentStart + nTlv.contentLen)
  };
  return key;
}

// ---- Ed25519 ----

// Ed25519 SPKI 固定前缀（RFC 8410：SEQUENCE{ SEQUENCE{ OID 1.3.101.112 },
// BIT STRING{ 0x00, 32 字节裸钥 } }），共 12 字节。
const ED25519_SPKI_PREFIX: number[] = [0x30, 0x2A, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x70, 0x03, 0x21, 0x00];

// HUKS 导出的 Ed25519 公钥 → 32 字节裸公钥。接受两种形状：
// ① 44 字节 SPKI DER（官方文档《密钥导出》声明的导出格式，主路径）；
// ② 32 字节裸钥（《密钥导入介绍》格式表对 Ed25519/X25519 公钥的描述，防御兼容）。
// 其他形状抛 STORE_HUKS_EXPORT。
export function ed25519RawFromSpki(pub: Uint8Array): Uint8Array {
  if (pub.length === 32) {
    return pub.slice();
  }
  if (pub.length === ED25519_SPKI_PREFIX.length + 32) {
    let match = true;
    for (let i = 0; i < ED25519_SPKI_PREFIX.length; i++) {
      if (pub[i] !== ED25519_SPKI_PREFIX[i]) {
        match = false;
        break;
      }
    }
    if (match) {
      return pub.slice(ED25519_SPKI_PREFIX.length, pub.length);
    }
  }
  throw AppError.app(ErrorCode.STORE_HUKS_EXPORT,
    'Ed25519 公钥形状异常（长度 ' + pub.length + '，期望 44 字节 SPKI 或 32 字节裸钥）');
}

// ---- wire blob 组装 ----

// Ed25519 wire blob：string "ssh-ed25519" + string(32 字节裸公钥)。
export function buildEd25519Blob(raw32: Uint8Array): Uint8Array {
  if (raw32.length !== 32) {
    throw AppError.app(ErrorCode.STORE_HUKS_EXPORT,
      'Ed25519 公钥长度异常: ' + raw32.length);
  }
  return concatBytes([sshString(asciiBytes('ssh-ed25519')), sshString(raw32)]);
}

// RSA wire blob：string "ssh-rsa" + mpint e + mpint n（RFC 4253 §6.6，e 在前）。
export function buildRsaBlob(key: RsaPublicKey): Uint8Array {
  return concatBytes([sshString(asciiBytes('ssh-rsa')),
    sshString(toMpi(key.e)), sshString(toMpi(key.n))]);
}

// ---- authorized_keys 单行 ----

// 组装单行："<type> <base64(blob)> [comment]"。comment 为空时省略尾段。
export function openSshLine(keyType: string, blob: Uint8Array, comment: string): string {
  const b64 = base64Encode(blob);
  if (comment === '') {
    return keyType + ' ' + b64;
  }
  return keyType + ' ' + b64 + ' ' + comment;
}

// 校验一行 authorized_keys 是否满足 native 侧 DecodeOpenSshPublicKey 的全部
// 约束（SshSession.cpp 逐条镜像：空白切分、严格 base64、blob 以算法名 string
// 开头且与首个 token 逐字节一致）。generate/export 组装完成后自检，提前在
// ArkTS 层暴露"native 会拒绝"的问题，而不是等到认证时才炸。
export function checkOpenSshLine(line: string): boolean {
  let p = 0;
  const n = line.length;
  const isWs = (c: number): boolean => c === 32 || c === 9 || c === 13 || c === 10;
  while (p < n && isWs(line.charCodeAt(p))) {
    p++;
  }
  const typeStart = p;
  while (p < n && !isWs(line.charCodeAt(p))) {
    p++;
  }
  const type = line.substring(typeStart, p);
  while (p < n && isWs(line.charCodeAt(p))) {
    p++;
  }
  const b64Start = p;
  while (p < n && !isWs(line.charCodeAt(p))) {
    p++;
  }
  const b64 = line.substring(b64Start, p);
  if (type.length === 0 || b64.length === 0) {
    return false;
  }
  const blob = base64Decode(b64);
  if (blob === null) {
    return false;
  }
  if (blob.length < 4) {
    return false;
  }
  const nameLen = (blob[0] << 24) | (blob[1] << 16) | (blob[2] << 8) | blob[3];
  if (nameLen === 0 || nameLen > 64 || 4 + nameLen > blob.length) {
    return false;
  }
  if (type.length !== nameLen) {
    return false;
  }
  for (let i = 0; i < nameLen; i++) {
    if (type.charCodeAt(i) !== blob[4 + i]) {
      return false;
    }
  }
  return true;
}
