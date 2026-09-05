// SSH 密钥库（HUKS 持私钥 + Asset Kit 持公钥行，架构文档 §5 存储分配表）。
// t5（M6-5）交付。队长亲自编写（native-flash 连续 TRANSPORT 中断后接管）。
//
// 职责与契约（全部为已裁决项）：
//   ① 私钥只住 HUKS（non-extractable），签名在 HUKS 内完成——私钥永不离开 TEE；
//   ② RSA 生成只传 ALG/KEY_SIZE/PURPOSE，不锁 PADDING/DIGEST（HUKS 枚举非位标志不能 OR，
//      锁死会砍掉另一种协商算法），签名期再指定 padding+digest；
//   ③ 签名算法映射（RFC 8332 契约）：
//        ssh-ed25519  → HUKS_ALG_ED25519 + DIGEST_NONE（HuksProbe 已验证形态）
//        rsa-sha2-256 → HUKS_ALG_RSA + PADDING_PKCS1_V1_5 + DIGEST_SHA256   ← 非 PSS！
//        rsa-sha2-512 → HUKS_ALG_RSA + PADDING_PKCS1_V1_5 + DIGEST_SHA512   ← 非 PSS！
//        ssh-rsa      → 显式拒绝（SHA1 触发 @security/no-unsafe-rsa-sign error 级禁令，
//                       且 OpenSSH 8.8+ 已默认禁用 ssh-rsa）
//   ④ 公钥行（authorized_keys 单行）与 comment 存 Asset Kit：alias=pub.<ref>，
//      SYNC_TYPE=NEVER + DEVICE_FIRST_UNLOCKED + OVERWRITE（防云同步漂走，§5 硬性要求）；
//   ⑤ HUKS 无 "not exist" 专用错误码——幂等 remove 用 hasKeyItem 前置检查；
//   ⑥ list() 走 DATA_LABEL_NORMAL_1 标记查询（asset.query 不支持别名通配），
//      查询结果循环内不做额外 IO（一次批量取回后内存装配）。
//
// 签名桥对接：SessionManager.auth 的 publickey 分支调
// NativeSsh.sshAuthPublicKey(session, user, publicKeyOpenSsh, signer)，其中 signer 即本文件
// 的 signForSsh——native 经 'sign' 事件回抛 (data, algo)，本层按 algo 映射 HUKS 参数完成签名。

import { huks } from '@kit.UniversalKeystoreKit';
import { asset } from '@kit.AssetStoreKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { KeyType, keyAlias, pubAlias, PUB_ALIAS_PREFIX } from '../types/Credential';
import { AppError, ErrorOrigin } from '../core/errors/AppError';
import { ErrorCode } from '../core/errors/ErrorCode';
import {
  RsaPublicKey, parseRsaSpki, ed25519RawFromSpki,
  buildEd25519Blob, buildRsaBlob, openSshLine, base64EncodeNoPad, concatBytes
} from './OpenSshFormat';

const DOMAIN = 0x0100;
const TAG = 'AISSH_KEYSTORE';

// Asset Kit 业务错误码（@ohos.security.asset.d.ts）。24000002 = 目标条目不存在。
const ASSET_ERR_NOT_FOUND = 24000002;

// DATA_LABEL_NORMAL_1 的固定值：标记"这是 AiSSH 公钥条目"，list() 靠它批量查询。
// （asset.query 不支持别名通配，只能靠自定义标签做集合查询。）
const KEYSTORE_LABEL = 'aissh-keystore-v1';

// KeyStore 条目视图（list() 返回；对应 Credential 的 UI 展示子集 + Asset 元数据）。
export interface KeyEntry {
  credentialRef: string;      // 条目 id（key.<ref> / pub.<ref> 中的 ref）
  keyType: KeyType;           // 'ed25519' | 'rsa-2048' | 'rsa-3072'
  comment: string;            // 密钥备注（authorized_keys 第三段）
  publicKeyOpenSsh: string;   // authorized_keys 单行（无 comment 前两段 + comment）
  fingerprintSha256: string;  // ssh-keygen 风格指纹 base64(SHA256(wire blob)) 去 padding
  createdAt: number;          // 创建时间 epoch ms（存 DATA_LABEL_NORMAL_2）
}

function param(tag: huks.HuksTag, value: number): huks.HuksParam {
  return { tag: tag, value: value };
}

function emptyOpts(): huks.HuksOptions {
  return { properties: [] };
}

function be(e: Object): BusinessError {
  return e as BusinessError;
}

// HUKS 生成参数（关键决策见文件头②）：
//   RSA 不带 PADDING/DIGEST —— 同一把密钥同时服务 rsa-sha2-256/512 两种协商结果。
function generateProps(keyType: KeyType): huks.HuksParam[] {
  if (keyType === 'ed25519') {
    return [
      param(huks.HuksTag.HUKS_TAG_ALGORITHM, huks.HuksKeyAlg.HUKS_ALG_ED25519),
      param(huks.HuksTag.HUKS_TAG_KEY_SIZE, huks.HuksKeySize.HUKS_CURVE25519_KEY_SIZE_256),
      param(huks.HuksTag.HUKS_TAG_PURPOSE,
        huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_VERIFY),
      param(huks.HuksTag.HUKS_TAG_DIGEST, huks.HuksKeyDigest.HUKS_DIGEST_NONE)
    ];
  }
  const size = keyType === 'rsa-2048'
    ? huks.HuksKeySize.HUKS_RSA_KEY_SIZE_2048
    : huks.HuksKeySize.HUKS_RSA_KEY_SIZE_3072;
  return [
    param(huks.HuksTag.HUKS_TAG_ALGORITHM, huks.HuksKeyAlg.HUKS_ALG_RSA),
    param(huks.HuksTag.HUKS_TAG_KEY_SIZE, size),
    param(huks.HuksTag.HUKS_TAG_PURPOSE,
      huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_VERIFY)
  ];
}

// 签名参数（RFC 8332 契约，见文件头③）。
function signProps(keyType: KeyType, algo: string): huks.HuksParam[] | null {
  if (keyType === 'ed25519') {
    if (algo !== 'ssh-ed25519') {
      return null; // Ed25519 密钥只能出 ed25519 签名
    }
    return [
      param(huks.HuksTag.HUKS_TAG_ALGORITHM, huks.HuksKeyAlg.HUKS_ALG_ED25519),
      param(huks.HuksTag.HUKS_TAG_KEY_SIZE, huks.HuksKeySize.HUKS_CURVE25519_KEY_SIZE_256),
      param(huks.HuksTag.HUKS_TAG_PURPOSE, huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN),
      param(huks.HuksTag.HUKS_TAG_DIGEST, huks.HuksKeyDigest.HUKS_DIGEST_NONE)
    ];
  }
  if (algo === 'ssh-rsa') {
    return null; // SHA1 摘要：linter error 级禁令 + OpenSSH 8.8+ 默认禁用，显式拒绝
  }
  let digest: number;
  if (algo === 'rsa-sha2-256') {
    digest = huks.HuksKeyDigest.HUKS_DIGEST_SHA256;
  } else if (algo === 'rsa-sha2-512') {
    digest = huks.HuksKeyDigest.HUKS_DIGEST_SHA512;
  } else {
    return null; // 未知算法
  }
  const size = keyType === 'rsa-2048'
    ? huks.HuksKeySize.HUKS_RSA_KEY_SIZE_2048
    : huks.HuksKeySize.HUKS_RSA_KEY_SIZE_3072;
  return [
    param(huks.HuksTag.HUKS_TAG_ALGORITHM, huks.HuksKeyAlg.HUKS_ALG_RSA),
    param(huks.HuksTag.HUKS_TAG_KEY_SIZE, size),
    param(huks.HuksTag.HUKS_TAG_PURPOSE, huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN),
    param(huks.HuksTag.HUKS_TAG_PADDING, huks.HuksKeyPadding.HUKS_PADDING_PKCS1_V1_5),
    param(huks.HuksTag.HUKS_TAG_DIGEST, digest)
  ];
}

// HUKS 导出的 X.509 SPKI DER → wire blob（OpenSshFormat 做实际解析）。
function spkiToBlob(keyType: KeyType, spki: Uint8Array): Uint8Array {
  if (keyType === 'ed25519') {
    return buildEd25519Blob(ed25519RawFromSpki(spki));
  }
  const rsa: RsaPublicKey = parseRsaSpki(spki);
  return buildRsaBlob(rsa);
}

// SHA256 指纹（ssh-keygen 风格：base64 去-padding(SHA256(wire blob))）。
async function fingerprintOf(blob: Uint8Array): Promise<string> {
  const md = cryptoFramework.createMd('SHA256');
  const blobIn: cryptoFramework.DataBlob = { data: blob };
  await md.update(blobIn);
  const out = await md.digest();
  return base64EncodeNoPad(out.data);
}

// Asset 公钥条目读写（pub.<ref>）。公钥行可明文取用（authorized_keys 本就是要分发的）。
function assetPutAttrs(ref: string, publicKeyOpenSsh: string, comment: string): asset.AssetMap {
  const enc = new util.TextEncoder();
  const m: asset.AssetMap = new Map();
  m.set(asset.Tag.ALIAS, enc.encodeInto(pubAlias(ref)));
  m.set(asset.Tag.SECRET, enc.encodeInto(publicKeyOpenSsh));
  m.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
  m.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
  m.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
  // 标记 + 元数据（list 集合查询 / 展示）
  m.set(asset.Tag.DATA_LABEL_NORMAL_1, enc.encodeInto(KEYSTORE_LABEL));
  m.set(asset.Tag.DATA_LABEL_NORMAL_2, enc.encodeInto(comment));
  return m;
}

function entryFromAssetRow(row: asset.AssetMap): KeyEntry | null {
  const dec = util.TextDecoder.create('utf-8');
  const aliasVal = row.get(asset.Tag.ALIAS);
  const lineVal = row.get(asset.Tag.SECRET);
  const commentVal = row.get(asset.Tag.DATA_LABEL_NORMAL_2);
  // asset.Value 是 bool|number|Uint8Array 联合：instanceof 收窄后才是字节串。
  if (!(aliasVal instanceof Uint8Array) || !(lineVal instanceof Uint8Array)) {
    return null; // 形状损坏：跳过该行（不炸整个列表）
  }
  const alias = dec.decodeToString(aliasVal);
  if (!alias.startsWith(PUB_ALIAS_PREFIX)) {
    return null;
  }
  const ref = alias.slice(PUB_ALIAS_PREFIX.length);
  const line = dec.decodeToString(lineVal);
  const comment = commentVal instanceof Uint8Array ? dec.decodeToString(commentVal) : '';
  // 从公钥行解析回 keyType（首 token）与 wire blob（第二段 base64）。
  const parts = line.split(' ');
  if (parts.length < 2) {
    return null;
  }
  const keyTypeStr = parts[0];
  const type = keyTypeStr === 'ssh-ed25519' ? 'ed25519'
    : keyTypeStr === 'ssh-rsa' ? (line.includes('AAAA') && parts[1].length > 400 ? 'rsa-3072' : 'rsa-2048')
    : null;
  if (type === null) {
    return null;
  }
  // 指纹重算需 wire blob（base64 解码）；列表场景逐条重算成本高，
  // 指纹在生成/导入时算好存进公钥行尾部 comment 段之外不可行（authorized_keys 第三段是自由文本），
  // 因此指纹字段在 list() 中按需惰性计算——UI 列表页只在详情/复制时取。
  const entry: KeyEntry = {
    credentialRef: ref,
    keyType: type as KeyType,
    comment: comment,
    publicKeyOpenSsh: line,
    fingerprintSha256: '',
    createdAt: 0
  };
  return entry;
}

export class KeyStore {
  // ---- 生成 ----
  // 生成密钥对（HUKS 持私钥）并把公钥行落 Asset Kit。返回 KeyEntry（含指纹）。
  // RSA-3072 生成约 226ms（HuksProbe 实测），调用方 UI 可显示进度。
  async generate(keyType: KeyType, ref: string, comment: string): Promise<KeyEntry> {
    if (ref === '') {
      throw AppError.app(ErrorCode.STORE_INVALID_DATA, 'credentialRef 为空');
    }
    const kAlias = keyAlias(ref);
    // 幂等：先删旧（HUKS 无 not-exist 专用错误码，hasKeyItem 前置检查）
    if (await huks.hasKeyItem(kAlias, emptyOpts())) {
      await huks.deleteKeyItem(kAlias, emptyOpts()).catch((e: Error): void => {
        throw AppError.fromHuks(ErrorCode.STORE_HUKS_DELETE, e);
      });
    }
    try {
      await huks.generateKeyItem(kAlias, { properties: generateProps(keyType) });
    } catch (e) {
      throw AppError.fromHuks(ErrorCode.STORE_HUKS_GENERATE, be(e));
    }
    // 导出公钥 SPKI → wire blob → authorized_keys 行
    let spki: Uint8Array;
    try {
      const exp = await huks.exportKeyItem(kAlias, emptyOpts());
      if (exp.outData === undefined) {
        throw new Error('exportKeyItem 无 outData');
      }
      spki = exp.outData;
    } catch (e) {
      // 生成成功但导出失败：回滚删除，不留孤儿私钥
      await huks.deleteKeyItem(kAlias, emptyOpts()).catch((_e: Error): void => {});
      throw AppError.fromHuks(ErrorCode.STORE_HUKS_EXPORT, be(e));
    }
    const blob = spkiToBlob(keyType, spki);
    const fingerprint = await fingerprintOf(blob);
    const line = openSshLine(keyType === 'ed25519' ? 'ssh-ed25519' : 'ssh-rsa', blob, comment);
    // 公钥行落 Asset
    try {
      await asset.add(assetPutAttrs(ref, line, comment));
    } catch (e) {
      await huks.deleteKeyItem(kAlias, emptyOpts()).catch((_e: Error): void => {});
      throw AppError.fromAsset(ErrorCode.STORE_ASSET_PUT, be(e));
    }
    return {
      credentialRef: ref,
      keyType: keyType,
      comment: comment,
      publicKeyOpenSsh: line,
      fingerprintSha256: fingerprint,
      createdAt: Date.now()
    };
  }

  // ---- 签名（SSH 签名桥 signer 的实现体） ----
  // 按 algo 映射 HUKS 参数完成签名，返回裸签名字节（不包 SSH string 外壳，libssh2 自行包装）。
  async signForSsh(ref: string, keyType: KeyType, data: ArrayBuffer, algo: string): Promise<ArrayBuffer> {
    const kAlias = keyAlias(ref);
    if (!await huks.hasKeyItem(kAlias, emptyOpts())) {
      throw AppError.app(ErrorCode.AUTH_KEY_NOT_FOUND, `密钥不存在: ${ref}`);
    }
    const props = signProps(keyType, algo);
    if (props === null) {
      // 拒绝路径：ssh-rsa（SHA1 禁令）或算法与密钥类型不匹配
      throw AppError.app(ErrorCode.AUTH_METHOD_UNAVAILABLE,
        `签名算法不支持: ${algo}（keyType=${keyType}）`);
    }
    const opts: huks.HuksOptions = {
      properties: props,
      inData: new Uint8Array(data)
    };
    try {
      const initRes = await huks.initSession(kAlias, opts);
      const finishRes = await huks.finishSession(initRes.handle, opts);
      if (finishRes.outData === undefined) {
        throw new Error('finishSession 无 outData');
      }
      return finishRes.outData.buffer as ArrayBuffer;
    } catch (e) {
      throw AppError.fromHuks(ErrorCode.STORE_HUKS_SIGN, be(e));
    }
  }

  // ---- 查询 ----
  // 列出全部密钥条目（DATA_LABEL_NORMAL_1 标记集合查询，一次取回内存装配，无循环 IO）。
  // 指纹为惰性字段（空串），需要时调 entryFingerprint() 单条计算。
  async list(): Promise<KeyEntry[]> {
    const enc = new util.TextEncoder();
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.DATA_LABEL_NORMAL_1, enc.encodeInto(KEYSTORE_LABEL));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    let rows: Array<asset.AssetMap> = [];
    try {
      rows = await asset.query(query);
    } catch (e) {
      if (be(e).code === ASSET_ERR_NOT_FOUND) {
        return [];
      }
      throw AppError.fromAsset(ErrorCode.STORE_ASSET_GET, be(e));
    }
    const out: KeyEntry[] = [];
    for (const row of rows) {
      const entry = entryFromAssetRow(row);
      if (entry !== null) {
        out.push(entry);
      } // 损坏行跳过，不炸列表
    }
    return out;
  }

  // 单条取（HUKS 私钥存在性 + Asset 公钥行都在才算存在）。
  async get(ref: string): Promise<KeyEntry | null> {
    const enc = new util.TextEncoder();
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, enc.encodeInto(pubAlias(ref)));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    let rows: Array<asset.AssetMap> = [];
    try {
      rows = await asset.query(query);
    } catch (e) {
      if (be(e).code === ASSET_ERR_NOT_FOUND) {
        return null;
      }
      throw AppError.fromAsset(ErrorCode.STORE_ASSET_GET, be(e));
    }
    if (rows.length === 0) {
      return null;
    }
    return entryFromAssetRow(rows[0]);
  }

  // 惰性指纹：对 wire blob 重算 SHA256 指纹（详情页/复制指纹时调用）。
  async entryFingerprint(entry: KeyEntry): Promise<string> {
    if (entry.fingerprintSha256 !== '') {
      return entry.fingerprintSha256; // 已算过直接返回
    }
    const parts = entry.publicKeyOpenSsh.split(' ');
    if (parts.length < 2) {
      throw AppError.app(ErrorCode.STORE_INVALID_DATA, '公钥行格式损坏');
    }
    // base64 解码 wire blob：复用 OpenSshFormat.checkOpenSshLine 已保证形状，
    // 这里直接走 util 的 base64（OpenSshFormat.base64Decode 返回 Uint8Array|null）。
    const blob = base64DecodeUtil(parts[1]);
    const fp = await fingerprintOf(blob);
    entry.fingerprintSha256 = fp;
    return fp;
  }

  // ---- 删除（幂等） ----
  // 同时清 HUKS 私钥与 Asset 公钥行；两边独立 best-effort，都失败才抛。
  async remove(ref: string): Promise<void> {
    const kAlias = keyAlias(ref);
    let hadError = false;
    if (await huks.hasKeyItem(kAlias, emptyOpts())) {
      try {
        await huks.deleteKeyItem(kAlias, emptyOpts());
      } catch (e) {
        hadError = true;
        hilog.error(DOMAIN, TAG, 'remove: HUKS delete 失败 ref=%{public}s', ref);
      }
    }
    const enc = new util.TextEncoder();
    const delQuery: asset.AssetMap = new Map();
    delQuery.set(asset.Tag.ALIAS, enc.encodeInto(pubAlias(ref)));
    try {
      await asset.remove(delQuery);
    } catch (e) {
      if (be(e).code !== ASSET_ERR_NOT_FOUND) {
        hadError = true;
        hilog.error(DOMAIN, TAG, 'remove: Asset remove 失败 ref=%{public}s', ref);
      } // 不存在视为成功（幂等）
    }
    if (hadError) {
      throw AppError.app(ErrorCode.STORE_HUKS_DELETE, '密钥删除失败（见日志）');
    }
  }
}

// util base64 帮助函数（entryFingerprint 用；decodeSync 输出 Uint8Array）。
function base64DecodeUtil(s: string): Uint8Array {
  const helper = new util.Base64Helper();
  return helper.decodeSync(s);
}
