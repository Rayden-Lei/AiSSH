// TOFU 主机指纹确认弹窗（架构文档 §5 TOFU 流程 / t6 M6-6 交付）。
// 两态：
//   first  —— 首次连接：展示 type + SHA-256 指纹，[信任并连接] / [取消]。
//   changed —— 指纹变更：红色阻断样式，默认动作是[中止连接]；
//             [替换并继续] 需展开后重输 host alias 二次确认（输入匹配才可提交）。
// 不用 @CustomDialog 而用自绘遮罩组件：连接流程是异步的（connect → 等用户决策
// → resolve Promise），自绘组件由父页面 @State 驱动渲染，数据流完全受控，
// 避免 CustomDialogController builder 参数构造时快照、重建时机等问题。
// 错误码映射（core/errors/ErrorCode）：用户中止首见 = SSH_HOSTKEY_REJECTED；
// 指纹不一致 = SSH_HOSTKEY_MISMATCH（由会话层抛出，UI 只负责呈现与收集决策）。

// 用户决策。'accept' 仅在 first 态出现；'replace' 仅在 changed 态且 alias 二确通过。
export type FpDecision = 'accept' | 'abort' | 'replace';

// 一次待确认的主机密钥事实。changed 态的 old* 字段为已存指纹（KnownHostsStore），
// keyType/sha256Base64 为本次连接实际收到的新指纹（native HostKeyInfo）。
export class FpVerifyRequest {
  mode: 'first' | 'changed' = 'first';
  host: string = '';
  port: number = 22;
  keyType: string = '';          // 本次收到的主机公钥类型（如 ssh-ed25519）
  sha256Base64: string = '';     // 本次收到的指纹（base64，无 SHA256: 前缀）
  oldKeyType: string = '';       // changed 态：已存类型
  oldSha256Base64: string = '';  // changed 态：已存指纹
  expectAlias: string = '';      // changed 态二确的期待输入（Host.alias，空则 Host.host）

  constructor(mode: 'first' | 'changed', host: string, port: number,
              keyType: string, sha256Base64: string) {
    this.mode = mode;
    this.host = host;
    this.port = port;
    this.keyType = keyType;
    this.sha256Base64 = sha256Base64;
  }
}

@Component
export struct FingerprintDialog {
  request: FpVerifyRequest = new FpVerifyRequest('first', '', 22, '', '');
  onDecide: (d: FpDecision) => void = (_d: FpDecision): void => {};

  @State private replaceOpen: boolean = false; // changed 态：alias 二确输入区展开
  @State private aliasInput: string = '';

  private isChanged(): boolean {
    return this.request.mode === 'changed';
  }

  // 二确匹配。expectAlias 为空串时视为数据异常，一律不匹配（防"空输入直通"漏洞，
  // HostListPage 填 request 时也做了 host 兜底，这里是双保险）。
  private aliasMatched(): boolean {
    return this.request.expectAlias !== ''
      && this.aliasInput.trim() === this.request.expectAlias;
  }

  build() {
    Stack() {
      // 遮罩：点击 = 中止（TOFU 安全语义：默认拒绝）。
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .onClick((): void => { this.onDecide('abort'); })

      // 卡片本体
      Column({ space: 12 }) {
        Text(this.isChanged() ? '主机指纹已变更' : '验证主机指纹')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.isChanged() ? $r('app.color.danger') : $r('app.color.text_primary'))

        Text(this.isChanged()
          ? '该主机的指纹与已保存的不一致，可能是服务器重装，也可能是中间人攻击。为安全起见默认中止连接。'
          : '首次连接到该主机。请核对下方指纹是否与服务器管理员的公布值一致。')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .lineHeight(19)

        Text(this.request.host + ':' + this.request.port.toString())
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))

        if (this.isChanged()) {
          // 变更态：新旧指纹对比
          Column({ space: 8 }) {
            Column({ space: 4 }) {
              Text('本次收到（新）')
                .fontSize(11)
                .fontColor($r('app.color.danger'))
              Text(this.request.keyType)
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
              Text('SHA256:' + this.request.sha256Base64)
                .fontSize(12)
                .fontFamily('CascadiaMono')
                .fontColor($r('app.color.danger'))
                .wordBreak(WordBreak.BREAK_ALL)
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(10)
            .borderRadius(8)
            .backgroundColor($r('app.color.danger_bg'))

            Column({ space: 4 }) {
              Text('已保存（旧）')
                .fontSize(11)
                .fontColor($r('app.color.text_tertiary'))
              Text(this.request.oldKeyType)
                .fontSize(12)
                .fontColor($r('app.color.text_tertiary'))
              Text('SHA256:' + this.request.oldSha256Base64)
                .fontSize(12)
                .fontFamily('CascadiaMono')
                .fontColor($r('app.color.text_tertiary'))
                .wordBreak(WordBreak.BREAK_ALL)
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(10)
            .borderRadius(8)
            .backgroundColor($r('app.color.result_bg'))
          }
          .width('100%')

          // 默认动作：中止连接（危险阻断样式）
          Button('中止连接')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.on_accent'))
            .backgroundColor($r('app.color.danger'))
            .width('100%')
            .height(42)
            .borderRadius(8)
            .onClick((): void => { this.onDecide('abort'); })

          if (!this.replaceOpen) {
            Button('替换并继续')
              .fontSize(14)
              .fontColor($r('app.color.danger'))
              .backgroundColor(Color.Transparent)
              .borderRadius(8)
              .width('100%')
              .height(38)
              .onClick((): void => { this.replaceOpen = true; })
          } else {
            // 二次确认：重输 host alias，匹配才允许提交
            Column({ space: 8 }) {
              Text('输入主机别名 "' + this.request.expectAlias + '" 以确认替换：')
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
              TextInput({ placeholder: 'host alias', text: this.aliasInput })
                .fontSize(14)
                .height(40)
                .backgroundColor($r('app.color.input_bg'))
                .borderRadius(8)
                .onChange((v: string): void => { this.aliasInput = v; })
              Button('确认替换指纹并连接')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.aliasMatched() ? $r('app.color.on_accent') : $r('app.color.text_tertiary'))
                .backgroundColor(this.aliasMatched() ? $r('app.color.danger') : $r('app.color.result_bg'))
                .width('100%')
                .height(42)
                .borderRadius(8)
                .enabled(this.aliasMatched())
                .onClick((): void => { this.onDecide('replace'); })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
        } else {
          // 首见态：单指纹展示
          Column({ space: 4 }) {
            Text(this.request.keyType)
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
            Text('SHA256:' + this.request.sha256Base64)
              .fontSize(12)
              .fontFamily('CascadiaMono')
              .fontColor($r('app.color.text_primary'))
              .wordBreak(WordBreak.BREAK_ALL)
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(12)
          .borderRadius(8)
          .backgroundColor($r('app.color.result_bg'))

          Button('信任并连接')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.on_accent'))
            .backgroundColor($r('app.color.accent'))
            .width('100%')
            .height(42)
            .borderRadius(8)
            .onClick((): void => { this.onDecide('accept'); })

          Button('取消')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor(Color.Transparent)
            .borderRadius(8)
            .width('100%')
            .height(38)
            .onClick((): void => { this.onDecide('abort'); })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .width('86%')
      .padding(18)
      .borderRadius(14)
      .backgroundColor($r('app.color.card_bg'))
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
  }
}
