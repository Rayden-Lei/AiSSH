// 主机编辑页（t6 / M6-6 交付）。路由名 EditHost（架构文档 §6）。
// onReady param 判空分流：'' / undefined → 新建；非空 hostId → 编辑（加载档案）。
// 表单字段与 types/Host 的 Host 一一对应；保存走 HostRepository（单例，经
// AppServices），密码模式额外走 CredentialVault（Asset Kit）。
// 公钥模式的密钥列表来自 KeyStore（M6-5 / T5 交付）；T5 未接入前本页展示
// 空态并提供跳转密钥管理入口，不阻塞密码模式主机的新建/编辑。

import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Host, AuthMethod } from '../types/Host';
import { Credential } from '../types/Credential';
import { appServices, AppServices } from './AppServices';

const LOG_DOMAIN: number = 0x0620; // M6 UI 层
const LOG_TAG = 'AiSSH.EditHost';

@Component
export struct EditHostPage {
  private pathStack: NavPathStack | null = null;

  // ---- 表单状态 ----
  @State private isEdit: boolean = false;
  @State private editId: string = '';
  @State private alias: string = '';
  @State private hostField: string = '';
  @State private portField: string = '22';
  @State private user: string = '';
  @State private password: string = '';
  @State private authMethod: AuthMethod = 'password';
  @State private credentialRef: string = '';
  @State private terminalType: string = 'xterm-256color';
  @State private keepAliveField: string = '60';

  @State private pwdSaved: boolean = false;      // 编辑模式：Asset 中已有密码
  @State private credentials: Credential[] = []; // 可选密钥列表（T5 接入后填充）
  @State private errText: string = '';
  @State private saving: boolean = false;
  @State private loaded: boolean = false;        // 编辑模式异步加载完成标记

  private svc: AppServices | null = null;

  aboutToAppear(): void {
    // getContext(this) 已废弃（API 26 警告），用 UIContext.getHostContext。
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      this.svc = appServices(ctx);
    }
  }

  private async loadForEdit(hostId: string): Promise<void> {
    const svc = this.svc;
    if (svc === null) {
      return;
    }
    try {
      const host = await svc.hostRepo.get(hostId);
      if (host === null) {
        // 档案被并发删除（列表页删除后 deep link 等）——按新建呈现并提示。
        this.errText = '主机不存在（可能已被删除），按新建主机处理';
        this.loaded = true;
        return;
      }
      this.alias = host.alias;
      this.hostField = host.host;
      this.portField = host.port.toString();
      this.user = host.user;
      this.authMethod = host.authMethod;
      this.credentialRef = host.credentialRef;
      this.terminalType = host.terminalType;
      this.keepAliveField = host.keepAliveSec.toString();
      try {
        this.pwdSaved = await svc.vault.getPassword(hostId) !== null;
      } catch (e) {
        // 密码查询失败不阻塞编辑（保持"未保存"呈现，保存时若输入新密码会覆盖）；
        // 记录日志供排查 Asset 环境问题。
        this.pwdSaved = false;
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'query password failed: %{public}s', (e as Error).message);
      }
    } catch (e) {
      this.errText = '加载主机失败：' + (e as Error).message;
    } finally {
      this.loaded = true;
    }
  }

  // ---- 校验与保存 ----

  private validate(): string {
    if (this.hostField.trim() === '') {
      return '主机地址不能为空';
    }
    const port = parseInt(this.portField);
    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      return '端口必须在 1-65535 之间';
    }
    if (this.user.trim() === '') {
      return '用户名不能为空';
    }
    if (this.authMethod === 'publickey' && this.credentialRef === '') {
      return '公钥认证需要选择一个密钥';
    }
    const keepAlive = parseInt(this.keepAliveField);
    if (!Number.isInteger(keepAlive) || keepAlive < 0 || keepAlive > 3600) {
      return 'keep-alive 间隔必须在 0-3600 秒之间';
    }
    return '';
  }

  private async save(): Promise<void> {
    const svc = this.svc;
    if (svc === null || this.saving) {
      return;
    }
    const err = this.validate();
    if (err !== '') {
      this.errText = err;
      return;
    }
    this.saving = true;
    this.errText = '';
    try {
      const host = new Host();
      host.id = this.editId; // 空串 = 新建（HostRepository.save 生成新 id）
      host.alias = this.alias.trim();
      host.host = this.hostField.trim();
      host.port = parseInt(this.portField);
      host.user = this.user.trim();
      host.authMethod = this.authMethod;
      host.credentialRef = this.authMethod === 'publickey' ? this.credentialRef : '';
      host.terminalType = this.terminalType.trim() === '' ? 'xterm-256color' : this.terminalType.trim();
      host.keepAliveSec = parseInt(this.keepAliveField);
      const saved = await svc.hostRepo.save(host);

      // 密码：非空输入才写（编辑模式留空 = 保持已存密码不变）。
      if (this.authMethod === 'password' && this.password !== '') {
        await svc.vault.savePassword(saved.id, this.password);
      }
      // pop(result) 触发 HostListPage 注册的 onPop 回调精确刷新（保存路径）；
      // 系统返回键路径由 Index 的 navBarTick @Watch 兜底。
      this.pathStack?.pop(true);
    } catch (e) {
      this.errText = '保存失败：' + (e as Error).message;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'save host failed: %{public}s', (e as Error).message);
    } finally {
      this.saving = false;
    }
  }

  // ---- 表单小组件 ----

  @Builder
  private fieldLabel(label: string) {
    Text(label)
      .fontSize(12)
      .fontColor($r('app.color.text_secondary'))
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: 12 }) {
          if (this.errText !== '') {
            Text(this.errText)
              .fontSize(12)
              .fontColor($r('app.color.danger'))
              .width('100%')
              .padding(10)
              .borderRadius(8)
              .backgroundColor($r('app.color.danger_bg'))
          }

          // ---- 基本信息卡 ----
          Column({ space: 10 }) {
            this.fieldLabel('主机')
            TextInput({ placeholder: 'IP 或域名', text: this.hostField })
              .height(42)
              .backgroundColor($r('app.color.input_bg'))
              .borderRadius(8)
              .onChange((v: string): void => { this.hostField = v; })
            this.fieldLabel('端口')
            TextInput({ placeholder: '22', text: this.portField })
              .type(InputType.Number)
              .height(42)
              .backgroundColor($r('app.color.input_bg'))
              .borderRadius(8)
              .onChange((v: string): void => { this.portField = v; })
            this.fieldLabel('用户名')
            TextInput({ placeholder: 'root', text: this.user })
              .height(42)
              .backgroundColor($r('app.color.input_bg'))
              .borderRadius(8)
              .onChange((v: string): void => { this.user = v; })
            this.fieldLabel('别名（可选）')
            TextInput({ placeholder: '显示在列表上的名字', text: this.alias })
              .height(42)
              .backgroundColor($r('app.color.input_bg'))
              .borderRadius(8)
              .onChange((v: string): void => { this.alias = v; })
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(14)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_bg'))

          // ---- 认证卡 ----
          Column({ space: 10 }) {
            this.fieldLabel('认证方式')
            Row({ space: 8 }) {
              Button('密码')
                .fontSize(13)
                .height(34)
                .layoutWeight(1)
                .fontColor(this.authMethod === 'password'
                  ? $r('app.color.on_accent') : $r('app.color.text_secondary'))
                .backgroundColor(this.authMethod === 'password'
                  ? $r('app.color.accent') : $r('app.color.result_bg'))
                .borderRadius(8)
                .onClick((): void => { this.authMethod = 'password'; })
              Button('公钥')
                .fontSize(13)
                .height(34)
                .layoutWeight(1)
                .fontColor(this.authMethod === 'publickey'
                  ? $r('app.color.on_accent') : $r('app.color.text_secondary'))
                .backgroundColor(this.authMethod === 'publickey'
                  ? $r('app.color.accent') : $r('app.color.result_bg'))
                .borderRadius(8)
                .onClick((): void => { this.authMethod = 'publickey'; })
            }
            .width('100%')

            if (this.authMethod === 'password') {
              this.fieldLabel(this.pwdSaved ? '密码（已保存，留空保持不变）' : '密码')
              TextInput({
                placeholder: this.pwdSaved ? '••••••••' : '登录密码',
                text: this.password,
              })
                .type(InputType.Password)
                .height(42)
                .backgroundColor($r('app.color.input_bg'))
                .borderRadius(8)
                .onChange((v: string): void => { this.password = v; })
            } else {
              this.fieldLabel('密钥')
              if (this.credentials.length === 0) {
                // T5 KeyStore 未接入 / 无密钥：空态引导（不阻塞切换回密码模式）
                Column({ space: 8 }) {
                  Text('暂无可用密钥')
                    .fontSize(13)
                    .fontColor($r('app.color.text_tertiary'))
                  Button('去密钥管理创建')
                    .fontSize(13)
                    .height(34)
                    .fontColor($r('app.color.accent'))
                    .backgroundColor(Color.Transparent)
                    .borderRadius(8)
                    .onClick((): void => { this.pathStack?.pushPathByName('KeyManager', ''); })
                }
                .width('100%')
                .padding(12)
                .borderRadius(8)
                .backgroundColor($r('app.color.result_bg'))
              } else {
                // TODO(t5): KeyStore 落地后填 credentials 并渲染选择列表。
                Column({ space: 6 }) {
                  ForEach(this.credentials, (c: Credential) => {
                    Row() {
                      Text(c.comment !== '' ? c.comment : c.fingerprintSha256)
                        .fontSize(13)
                        .fontColor(this.credentialRef === c.id
                          ? $r('app.color.accent') : $r('app.color.text_primary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                      if (this.credentialRef === c.id) {
                        Text('✓')
                          .fontSize(13)
                          .fontColor($r('app.color.accent'))
                      }
                    }
                    .width('100%')
                    .padding(10)
                    .borderRadius(8)
                    .backgroundColor(this.credentialRef === c.id
                      ? $r('app.color.tab_active_bg') : $r('app.color.result_bg'))
                    .onClick((): void => { this.credentialRef = c.id; })
                  }, (c: Credential): string => c.id)
                }
                .width('100%')
              }
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(14)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_bg'))

          // ---- 高级卡 ----
          Column({ space: 10 }) {
            this.fieldLabel('终端类型（TERM）')
            TextInput({ placeholder: 'xterm-256color', text: this.terminalType })
              .height(42)
              .backgroundColor($r('app.color.input_bg'))
              .borderRadius(8)
              .onChange((v: string): void => { this.terminalType = v; })
            this.fieldLabel('keep-alive 间隔（秒）')
            TextInput({ placeholder: '60', text: this.keepAliveField })
              .type(InputType.Number)
              .height(42)
              .backgroundColor($r('app.color.input_bg'))
              .borderRadius(8)
              .onChange((v: string): void => { this.keepAliveField = v; })
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(14)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_bg'))

          // ---- 操作 ----
          Row({ space: 12 }) {
            Button('取消')
              .fontSize(15)
              .height(44)
              .layoutWeight(1)
              .fontColor($r('app.color.text_secondary'))
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(10)
              .enabled(!this.saving)
              .onClick((): void => { this.pathStack?.pop(); })
            Button('保存')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .height(44)
              .layoutWeight(1)
              .fontColor($r('app.color.on_accent'))
              .backgroundColor($r('app.color.accent'))
              .borderRadius(10)
              .enabled(!this.saving && this.loaded)
              .onClick((): void => { this.save(); })
          }
          .width('100%')
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 32 })
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring)
    }
    .title(this.isEdit ? '编辑主机' : '添加主机')
    .backgroundColor($r('app.color.page_bg'))
    .onReady((context: NavDestinationContext) => {
      this.pathStack = context.pathStack;
      // param 判空分流：非空 hostId = 编辑；'' / undefined / 非 string = 新建。
      // 断言为 string | undefined（本页 param 只由 pushPathByName('EditHost', ...) 传入，
      // 值域受限）；显式断言避免 unknown 中间变量触发 arkts-no-any-unknown。
      const p = context.pathInfo.param as string | undefined;
      const hostId = p !== undefined && p.length > 0 ? p : '';
      if (hostId !== '') {
        this.isEdit = true;
        this.editId = hostId;
        this.loadForEdit(hostId);
      } else {
        this.isEdit = false;
        this.editId = '';
        this.loaded = true;
      }
    })
  }
}
