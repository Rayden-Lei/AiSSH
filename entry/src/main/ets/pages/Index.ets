// 应用入口 / Navigation 宿主（t6 / M6-6 交付，架构文档 §6 路由）。
// pages/Index 是 main_pages.json 唯一登记页；所有真实页面为 views/ 下的
// NavDestination，经 navDestination builder 按名字符串 if/else 解析——零反射、
// 零 routerMap（后者依赖 buildFunction 字符串引用全局 @Builder 名，在
// toplevel/export 混淆下会白屏，正是 §6 要避开的坑）。
// HostList 作为 NavBar 首页内容内嵌（NavBar 不经过 onReady，pathStack 由
// @Provide('navStack') 注入）；pageMap 同时注册 HostList 分支保持 §6 字面一致。
// 调试表单（Ping / TCP Echo / Connect→exec）已迁至 SettingsPage（功能不丢）。

import { HostListPage } from '../views/HostListPage';
import { EditHostPage } from '../views/EditHostPage';
import { TerminalTabsPage } from '../views/TerminalTabsPage';
import { KeyManagerPage } from '../views/KeyManagerPage';
import { SettingsPage } from '../views/SettingsPage';
import { AboutPage } from '../views/AboutPage';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { sessionManager } from '../core/ssh/SessionManager';
import { defaultHostKeyPrompt } from '../views/AppServices';

const LOG_DOMAIN: number = 0x0620; // M6 UI 层
const LOG_TAG = 'AiSSH.Navigation';

@Entry
@Component
struct Index {
  // NavPathStack 经 @Provide 注入：NavBar 内嵌的 HostListPage（无 onReady）用
  // @Consume 获取；NavDestination 子页另走 onReady 的 context.pathStack，两路并存。
  @Provide('navStack') pathStack: NavPathStack = new NavPathStack();
  // NavBar 可见性 tick：子页 pop 返回（含系统返回键）时 onNavBarStateChange
  // 递增，HostListPage @Consume @Watch 触发列表刷新（lastConnectedAt 等）。
  @Provide('navBarTick') navBarTick: number = 0;

  // 路由表（§6）：name 字符串 → 页面组件。SftpBrowser 为 M7 页面，暂不注册。
  @Builder
  pageMap(name: string) {
    if (name === 'HostList') {
      HostListPage()
    } else if (name === 'EditHost') {
      EditHostPage()
    } else if (name === 'TerminalTabs') {
      TerminalTabsPage()
    } else if (name === 'KeyManager') {
      KeyManagerPage()
    } else if (name === 'Settings') {
      SettingsPage()
    } else if (name === 'About') {
      AboutPage()
    }
  }

  aboutToAppear(): void {
    // SessionManager 启动初始化（架构 §3：EntryAbility 或首个页面）。
    // 全局兜底 prompt = 一律拒绝；真正弹窗由 HostListPage 经
    // ConnectOptions.verifyHostKey per-call 注入（优先于全局）。
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      sessionManager.init(ctx, defaultHostKeyPrompt());
    }
    // 未知路由名防御性日志（builder 落空会白屏，出现即混淆 keep 表漏配）。
    // willShow：跳转前回调，to 为目标页 context（'navBar' 字符串表示首页）。
    this.pathStack.setInterception({
      willShow: (from: NavDestinationContext | NavBar, to: NavDestinationContext | NavBar,
        _operation: NavigationOperation, _isAnimated: boolean): void => {
        if (typeof to === 'string') {
          return; // 首页（NavBar），无路由名可查
        }
        const target = to as NavDestinationContext;
        const known: string[] = ['HostList', 'EditHost', 'TerminalTabs',
          'KeyManager', 'Settings', 'About'];
        if (known.indexOf(target.pathInfo.name) < 0) {
          hilog.error(LOG_DOMAIN, LOG_TAG,
            'unknown route name pushed: %{public}s (pageMap has no branch for it)',
            target.pathInfo.name);
        }
      }
    });
  }

  build() {
    Navigation(this.pathStack) {
      // NavBar 首页内容：主机列表。
      HostListPage()
    }
    .navDestination(this.pageMap)
    .mode(NavigationMode.Stack)
    .hideTitleBar(true)
    .backgroundColor($r('app.color.page_bg'))
    .onNavBarStateChange((visible: boolean): void => {
      // NavBar 重新可见 = 从子页返回主机列表 → 通知列表刷新。
      if (visible) {
        this.navBarTick = this.navBarTick + 1;
      }
    })
  }
}
