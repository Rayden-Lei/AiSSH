// 密钥管理页（t6 / M6-6 交付）。路由名 KeyManager（架构文档 §6）。
// M6-5（T5）KeyStore(HUKS) 未交付前的骨架版：列表容器 + 空态 + 生成入口占位。
// T5 落地后接入：KeyStore.list() 填充 Credential 列表、generate 流程（Ed25519
// 默认 / RSA-3072 可选，生成期间 LoadingProgress）、删除确认（HUKS + Asset 联动）。
// 骨架版不 import KeyStore（文件尚不存在，import 会编译失败）——接入时再补。

import { hilog } from '@kit.PerformanceAnalysisKit';
import { Credential } from '../types/Credential';

const LOG_DOMAIN: number = 0x0620; // M6 UI 层
const LOG_TAG = 'AiSSH.KeyManager';

@Component
export struct KeyManagerPage {
  @State private credentials: Credential[] = [];

  // TODO(t5): KeyStore 落地后的接入点：
  //   aboutToAppear → keyStore.list() → this.credentials
  //   generateKey(type) → LoadingProgress → keyStore.generate() → 刷新
  //   删除 → AlertDialog 确认 → keyStore.remove() → 刷新
  //   页面 param 可选携带 selectMode：EditHost 跳入选择密钥后 pop 回填 credentialRef。
  private onGenerateTap(): void {
    hilog.info(LOG_DOMAIN, LOG_TAG, 'generate tapped (T5 pending)');
    // AlertDialog.show 已废弃（API 26 警告），用 UIContext.showAlertDialog。
    this.getUIContext().showAlertDialog({
      title: '即将开放',
      message: '密钥生成基于 HUKS（M6-5），密钥管理功能随该任务交付后启用。',
      confirm: {
        value: '知道了',
        action: (): void => {}
      }
    });
  }

  build() {
    NavDestination() {
      Column() {
        if (this.credentials.length === 0) {
          Column({ space: 12 }) {
            Text('🔐')
              .fontSize(44)
              .fontColor($r('app.color.empty_icon'))
            Text('还没有密钥')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Text('生成一对 Ed25519 密钥，私钥保存在设备安全环境（HUKS）中，'
              + '永不出设备；将公钥添加到服务器的 authorized_keys 即可免密登录。')
              .fontSize(13)
              .fontColor($r('app.color.text_tertiary'))
              .textAlign(TextAlign.Center)
              .lineHeight(19)
              .padding({ left: 24, right: 24 })
            Button('生成密钥')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.on_accent'))
              .backgroundColor($r('app.color.accent'))
              .height(40)
              .padding({ left: 24, right: 24 })
              .borderRadius(20)
              .margin({ top: 8 })
              .onClick((): void => { this.onGenerateTap(); })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          // T5 接入后渲染密钥列表（keyType / comment / fingerprintSha256 / 删除）。
          List({ space: 10 }) {
            ForEach(this.credentials, (c: Credential) => {
              ListItem() {
                Column({ space: 4 }) {
                  Text(c.comment !== '' ? c.comment : c.id)
                    .fontSize(14)
                    .fontColor($r('app.color.text_primary'))
                  Text(c.keyType)
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'))
                  Text('SHA256:' + c.fingerprintSha256)
                    .fontSize(11)
                    .fontFamily('CascadiaMono')
                    .fontColor($r('app.color.text_tertiary'))
                    .wordBreak(WordBreak.BREAK_ALL)
                }
                .alignItems(HorizontalAlign.Start)
                .width('100%')
                .padding(14)
                .borderRadius(12)
                .backgroundColor($r('app.color.card_bg'))
              }
            }, (c: Credential): string => c.id)
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 16, right: 16, top: 8, bottom: 16 })
          .scrollBar(BarState.Auto)
        }
      }
      .width('100%')
      .height('100%')
    }
    .title('密钥管理')
    .backgroundColor($r('app.color.page_bg'))
  }
}
