import { describe, beforeAll, afterAll, it, expect } from '@ohos/hypium';
import { huks } from '@kit.UniversalKeystoreKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';

const TAG = 'HUKS_PROBE';
const DOMAIN = 0x0000;
const ED_ALIAS = 'aissh.probe.ed25519';
const RSA_ALIAS = 'aissh.probe.rsa3072';

const EMPTY_PROPS: huks.HuksParam[] = [];
const EMPTY_OPTS: huks.HuksOptions = { properties: EMPTY_PROPS };

function logOk(msg: string): void {
  hilog.info(DOMAIN, TAG, 'OK   %{public}s', msg);
}

function logErr(name: string, e: BusinessError): void {
  hilog.error(DOMAIN, TAG, 'FAIL %{public}s code=%{public}d msg=%{public}s',
    name, e.code, e.message);
}

function logFail(name: string, reason: string): void {
  hilog.error(DOMAIN, TAG, 'FAIL %{public}s reason=%{public}s', name, reason);
}

function prop(tag: huks.HuksTag, value: number): huks.HuksParam {
  const p: huks.HuksParam = { tag: tag, value: value };
  return p;
}

async function tryDelete(alias: string): Promise<void> {
  try {
    await huks.deleteKeyItem(alias, EMPTY_OPTS);
  } catch (_) {
    // not exists is fine
  }
}

export default function huksProbe(): void {
  describe('HuksProbe', () => {
    beforeAll(async () => {
      await tryDelete(ED_ALIAS);
      await tryDelete(RSA_ALIAS);
    });

    afterAll(async () => {
      await tryDelete(ED_ALIAS);
      await tryDelete(RSA_ALIAS);
    });

    it('ed25519_generate', 0, async () => {
      const props: huks.HuksParam[] = [
        prop(huks.HuksTag.HUKS_TAG_ALGORITHM, huks.HuksKeyAlg.HUKS_ALG_ED25519),
        prop(huks.HuksTag.HUKS_TAG_KEY_SIZE, huks.HuksKeySize.HUKS_CURVE25519_KEY_SIZE_256),
        prop(huks.HuksTag.HUKS_TAG_PURPOSE,
          huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_VERIFY),
        prop(huks.HuksTag.HUKS_TAG_DIGEST, huks.HuksKeyDigest.HUKS_DIGEST_NONE),
      ];
      const opts: huks.HuksOptions = { properties: props };
      try {
        await huks.generateKeyItem(ED_ALIAS, opts);
        const present: boolean = await huks.hasKeyItem(ED_ALIAS, EMPTY_OPTS);
        logOk(`ed25519.generate present=${present}`);
        expect(present).assertTrue();
      } catch (e) {
        logErr('ed25519.generate', e as BusinessError);
        expect(false).assertTrue();
      }
    });

    it('ed25519_sign_and_export', 0, async () => {
      try {
        const present: boolean = await huks.hasKeyItem(ED_ALIAS, EMPTY_OPTS);
        if (!present) {
          logFail('ed25519.sign_and_export', 'key missing — gen failed earlier');
          expect(false).assertTrue();
          return;
        }
        const data = new Uint8Array(32);
        for (let i = 0; i < 32; i++) {
          data[i] = i;
        }
        const signProps: huks.HuksParam[] = [
          prop(huks.HuksTag.HUKS_TAG_ALGORITHM, huks.HuksKeyAlg.HUKS_ALG_ED25519),
          prop(huks.HuksTag.HUKS_TAG_KEY_SIZE, huks.HuksKeySize.HUKS_CURVE25519_KEY_SIZE_256),
          prop(huks.HuksTag.HUKS_TAG_PURPOSE, huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN),
          prop(huks.HuksTag.HUKS_TAG_DIGEST, huks.HuksKeyDigest.HUKS_DIGEST_NONE),
        ];
        const signOpts: huks.HuksOptions = { properties: signProps, inData: data };

        const initRes: huks.HuksSessionHandle = await huks.initSession(ED_ALIAS, signOpts);
        const finishRes: huks.HuksReturnResult = await huks.finishSession(initRes.handle, signOpts);
        const sigLen: number = finishRes.outData !== undefined ? finishRes.outData.length : 0;
        logOk(`ed25519.sign sigLen=${sigLen} (expect 64)`);
        expect(sigLen).assertEqual(64);

        const exp: huks.HuksReturnResult = await huks.exportKeyItem(ED_ALIAS, EMPTY_OPTS);
        const pubLen: number = exp.outData !== undefined ? exp.outData.length : 0;
        logOk(`ed25519.export pubLen=${pubLen}`);
        expect(pubLen).assertLarger(0);
      } catch (e) {
        logErr('ed25519.sign_and_export', e as BusinessError);
        expect(false).assertTrue();
      }
    });

    it('rsa3072_generate', 0, async () => {
      const props: huks.HuksParam[] = [
        prop(huks.HuksTag.HUKS_TAG_ALGORITHM, huks.HuksKeyAlg.HUKS_ALG_RSA),
        prop(huks.HuksTag.HUKS_TAG_KEY_SIZE, huks.HuksKeySize.HUKS_RSA_KEY_SIZE_3072),
        prop(huks.HuksTag.HUKS_TAG_PURPOSE,
          huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_VERIFY),
        prop(huks.HuksTag.HUKS_TAG_DIGEST, huks.HuksKeyDigest.HUKS_DIGEST_SHA256),
        prop(huks.HuksTag.HUKS_TAG_PADDING, huks.HuksKeyPadding.HUKS_PADDING_PSS),
      ];
      const opts: huks.HuksOptions = { properties: props };
      try {
        await huks.generateKeyItem(RSA_ALIAS, opts);
        const present: boolean = await huks.hasKeyItem(RSA_ALIAS, EMPTY_OPTS);
        logOk(`rsa3072.generate present=${present}`);
        expect(present).assertTrue();
      } catch (e) {
        logErr('rsa3072.generate', e as BusinessError);
        expect(false).assertTrue();
      }
    });

    it('rsa3072_pss_sha256_sign_and_export', 0, async () => {
      try {
        const present: boolean = await huks.hasKeyItem(RSA_ALIAS, EMPTY_OPTS);
        if (!present) {
          logFail('rsa3072.sign_and_export', 'key missing — gen failed earlier');
          expect(false).assertTrue();
          return;
        }
        const data = new Uint8Array(128);
        for (let i = 0; i < 128; i++) {
          data[i] = i & 0xff;
        }
        const signProps: huks.HuksParam[] = [
          prop(huks.HuksTag.HUKS_TAG_ALGORITHM, huks.HuksKeyAlg.HUKS_ALG_RSA),
          prop(huks.HuksTag.HUKS_TAG_KEY_SIZE, huks.HuksKeySize.HUKS_RSA_KEY_SIZE_3072),
          prop(huks.HuksTag.HUKS_TAG_PURPOSE, huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN),
          prop(huks.HuksTag.HUKS_TAG_DIGEST, huks.HuksKeyDigest.HUKS_DIGEST_SHA256),
          prop(huks.HuksTag.HUKS_TAG_PADDING, huks.HuksKeyPadding.HUKS_PADDING_PSS),
        ];
        const signOpts: huks.HuksOptions = { properties: signProps, inData: data };

        const initRes: huks.HuksSessionHandle = await huks.initSession(RSA_ALIAS, signOpts);
        const finishRes: huks.HuksReturnResult = await huks.finishSession(initRes.handle, signOpts);
        const sigLen: number = finishRes.outData !== undefined ? finishRes.outData.length : 0;
        logOk(`rsa3072.sign sigLen=${sigLen} (expect 384)`);
        expect(sigLen).assertEqual(384);

        const exp: huks.HuksReturnResult = await huks.exportKeyItem(RSA_ALIAS, EMPTY_OPTS);
        const pubLen: number = exp.outData !== undefined ? exp.outData.length : 0;
        logOk(`rsa3072.export pubLen=${pubLen}`);
        expect(pubLen).assertLarger(0);
      } catch (e) {
        logErr('rsa3072.sign_and_export', e as BusinessError);
        expect(false).assertTrue();
      }
    });
  });
}
