// SSH 密码保险库（Asset Kit，架构文档 §5："需要明文取出"的 secret）。
// t2（M6-2）交付。alias 规则 pwd.<hostId>（types/Credential.ets 固化）。
// 写入策略（§5 硬性要求，防华为云同步把密码漂走）：
//   SYNC_TYPE = NEVER                      —— 永不跨设备同步
//   ACCESSIBILITY = DEVICE_FIRST_UNLOCKED  —— 设备首次解锁后即可用
// add 带 CONFLICT_RESOLUTION = OVERWRITE，天然 upsert，无需 add/update 两套路径。
// 全部 IO 经 Asset Kit，密码明文不落 preferences / 文件 / 日志。
// 公钥条目（pub.<ref>）属于 M6-5 KeyStore 任务，不在本文件。

import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { pwdAlias } from '../types/Credential';
import { AppError } from '../core/errors/AppError';
import { ErrorCode } from '../core/errors/ErrorCode';

// Asset Kit 业务错误码（@ohos.security.asset.d.ts）。
const ASSET_ERR_NOT_FOUND = 24000002; // 目标条目不存在

export class CredentialVault {
  // 保存/覆盖主机密码。hostId 为空或 password 为空立即抛 STORE_INVALID_DATA
  // （SSH 不存在合法空密码，空值属于调用方 bug，宁可早失败）。
  async savePassword(hostId: string, password: string): Promise<void> {
    this.checkArgs(hostId, password);
    const encoder = new util.TextEncoder();
    const attrs: asset.AssetMap = new Map();
    attrs.set(asset.Tag.ALIAS, encoder.encodeInto(pwdAlias(hostId)));
    attrs.set(asset.Tag.SECRET, encoder.encodeInto(password));
    attrs.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER);
    attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    attrs.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    try {
      await asset.add(attrs);
    } catch (e) {
      throw AppError.fromAsset(ErrorCode.STORE_ASSET_PUT,
        e instanceof Error ? e : new Error(String(e)));
    }
  }

  // 取主机密码；未存过返回 null（EditHost 打开时区分"未保存"与"已保存"）。
  // 只按精确 alias 查询，RETURN_TYPE=ALL 携带明文返回（单条查询，官方推荐用法）。
  async getPassword(hostId: string): Promise<string | null> {
    if (hostId === '') {
      throw AppError.app(ErrorCode.STORE_INVALID_DATA,
        'hostId 为空');
    }
    const encoder = new util.TextEncoder();
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, encoder.encodeInto(pwdAlias(hostId)));
    query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    let rows: Array<asset.AssetMap> = [];
    try {
      rows = await asset.query(query);
    } catch (e) {
      const be = e as BusinessError;
      if (be.code === ASSET_ERR_NOT_FOUND) {
        return null;
      }
      throw AppError.fromAsset(ErrorCode.STORE_ASSET_GET,
        e instanceof Error ? e : new Error(String(e)));
    }
    if (rows.length === 0) {
      return null;
    }
    const secret = rows[0].get(asset.Tag.SECRET);
    if (secret === undefined) {
      throw AppError.fromAsset(ErrorCode.STORE_ASSET_GET,
        new Error('query 结果缺少 SECRET'));
    }
    // AssetMap 的值类型是 bool|number|Uint8Array 联合；SECRET 按契约必为 Uint8Array，
    // 其他类型说明条目损坏，显式报错不静默。
    if (!(secret instanceof Uint8Array)) {
      throw AppError.fromAsset(ErrorCode.STORE_ASSET_GET,
        new Error('SECRET 类型异常（非 Uint8Array）'));
    }
    return util.TextDecoder.create('utf-8').decodeToString(secret);
  }

  // 删除主机密码（移除主机时联动清理）。条目不存在视为成功（幂等）。
  async removePassword(hostId: string): Promise<void> {
    if (hostId === '') {
      throw AppError.app(ErrorCode.STORE_INVALID_DATA,
        'hostId 为空');
    }
    const encoder = new util.TextEncoder();
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, encoder.encodeInto(pwdAlias(hostId)));
    try {
      await asset.remove(query);
    } catch (e) {
      const be = e as BusinessError;
      if (be.code === ASSET_ERR_NOT_FOUND) {
        return;
      }
      throw AppError.fromAsset(ErrorCode.STORE_ASSET_REMOVE,
        e instanceof Error ? e : new Error(String(e)));
    }
  }

  // ---- 内部 ----

  private checkArgs(hostId: string, password: string): void {
    if (hostId === '') {
      throw AppError.app(ErrorCode.STORE_INVALID_DATA,
        'hostId 为空');
    }
    if (password === '') {
      throw AppError.app(ErrorCode.STORE_INVALID_DATA,
        'password 为空（SSH 不存在合法空密码）');
    }
  }
}
