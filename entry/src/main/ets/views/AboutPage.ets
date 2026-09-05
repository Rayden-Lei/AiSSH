// 关于页（t6 / M6-6 交付）。路由名 About（架构文档 §6）。
// 静态信息页：应用标识、目标形态、里程碑进度摘要。无任何业务 IO。

@Component
export struct AboutPage {
  build() {
    NavDestination() {
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 8 }) {
            Text('AiSSH')
              .fontSize(30)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text('HarmonyOS Next 原生 SSH 客户端')
              .fontSize(14)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .padding({ top: 24, bottom: 8 })

          this.section('架构',
            'SSH 内核：libssh2 + mbedtls（NAPI / C++，事件驱动 worker）\n' +
            '终端渲染：自研 VT 解析 + ArkUI 文本渲染\n' +
            '凭据存储：HUKS（私钥不出安全环境）+ Asset Kit')

          this.section('里程碑',
            'M1-M4  SSH 内核（连接 / 认证 / exec / shell 流）——已完成\n' +
            'M5     VT 解析 + 终端渲染——已完成\n' +
            'M6     持久化 / Navigation / TOFU / 公钥认证——进行中\n' +
            'M7     SFTP / 端口转发 / 多会话保活——规划中')

          this.section('开源组件',
            'libssh2 1.11.1（MIT）\nmbedtls 3.6.2（Apache-2.0）\n' +
            'Cascadia Mono 字体（SIL OFL 1.1）')

          Text('libssh2 与 mbedtls 以源码形式静态链接进应用，许可文件随源码仓库分发。')
            .fontSize(12)
            .fontColor($r('app.color.text_tertiary'))
            .lineHeight(17)
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 24 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .title('关于')
    .backgroundColor($r('app.color.page_bg'))
  }

  @Builder
  private section(title: string, body: string) {
    Column({ space: 6 }) {
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      Text(body)
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
        .lineHeight(20)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .borderRadius(12)
    .backgroundColor($r('app.color.card_bg'))
  }
}
