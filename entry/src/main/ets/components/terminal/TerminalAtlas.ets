// 字形图集（Canvas 渲染后端的资产加载）。
// 资产由 tools/bake_atlas.py 离线烘焙（CascadiaMono → 等宽网格透明底 PNG +
// metrics.json，rawfile/atlas/），绕开 ArkUI Canvas ctx.font 不应用
// font.registerFont() 字体的坑。图集按"默认前景色 + ANSI 16 色"共 17 色 ×
// regular/bold 预染色（34 张静态 PNG，全部 drawImage 直取零运行时合成）；
// 256 色/truecolor 与图集未收录字符（CJK/emoji 等）由 TerminalCanvasRenderer
// 走 fillText 系统字体回退。
// 历史教训：初版曾做"运行时整图染色缓存"（白字形 + source-in），真彩色终端主题下
// 颜色数远超缓存上限，每帧重复全图合成打爆主线程（真机整机卡死）——已删。
// 前景色的任意精确着色是 GPU 后端（shader）的天然职责，Canvas 2D 不再尝试。

import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import resourceManager from '@ohos.resourceManager';

const LOG_DOMAIN: number = 0x0620; // M6 UI 层
const LOG_TAG: string = 'AiSSH.TerminalAtlas';

// metrics.json 的 ArkTS 视图（逐字段显式取值，不做整体断言）。
export class AtlasMetrics {
  scale: number = 3;      // 烘焙超采样倍率（drawImage 缩到 1/scale 得 vp 网格）
  fontSize: number = 10;  // 基准字号（vp），对齐 TerminalTheme.fontSize
  cellWidth: number = 18;   // 图集格宽（px）
  cellHeight: number = 39;  // 图集格高（px）
  cols: number = 32;        // 图集每行格数
  count: number = 0;        // 收录字符数
  charset: string = '';     // 收录字符（按格序排列）
  colorKeys: string[] = []; // 预染色图集 key（'default' 与 ANSI 序号 '0'..'15'）
}

export class TerminalAtlas {
  private static instance?: TerminalAtlas;
  private static loading?: Promise<TerminalAtlas>;

  // 单例并发加载：多个 TerminalView 同时取时只走一次 IO。
  static get(context: common.Context): Promise<TerminalAtlas> {
    if (TerminalAtlas.instance !== undefined) {
      return Promise.resolve(TerminalAtlas.instance);
    }
    if (TerminalAtlas.loading === undefined) {
      const inst = new TerminalAtlas();
      TerminalAtlas.loading = inst.load(context).then((): TerminalAtlas => {
        TerminalAtlas.instance = inst;
        return inst;
      });
    }
    return TerminalAtlas.loading;
  }

  readonly metrics: AtlasMetrics = new AtlasMetrics();
  // 预染色图集：key = colorKey + '|' + (bold ? 'b' : 'r')。
  private atlases: Map<string, image.PixelMap> = new Map();

  private constructor() {
  }

  get ready(): boolean {
    return this.atlases.size > 0;
  }

  // 字符在图集中的格序号；-1 = 未收录（运行时回退 fillText）。
  indexOf(ch: string): number {
    return this.metrics.charset.indexOf(ch);
  }

  // 按颜色 key（'default' 或 ANSI 序号串）取字形图；未烘焙的 key 返回 undefined。
  glyphByColorKey(colorKey: string, bold: boolean): image.PixelMap | undefined {
    return this.atlases.get(colorKey + (bold ? '|b' : '|r'));
  }

  private async load(context: common.Context): Promise<void> {
    const rm = context.resourceManager;
    const raw = await rm.getRawFileContent('atlas/metrics.json');
    const text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(raw.buffer));
    const obj = JSON.parse(text) as Record<string, Object>;
    this.metrics.scale = Number(obj['scale'] ?? 3);
    this.metrics.fontSize = Number(obj['fontSize'] ?? 10);
    this.metrics.cellWidth = Number(obj['cellWidth'] ?? 18);
    this.metrics.cellHeight = Number(obj['cellHeight'] ?? 39);
    this.metrics.cols = Number(obj['cols'] ?? 32);
    this.metrics.count = Number(obj['count'] ?? 0);
    this.metrics.charset = String(obj['charset'] ?? '');
    // colorKeys：'default' + ANSI 序号串（bake_atlas.py FILL_COLORS 的 key 列表）。
    const rawKeys = obj['colorKeys'] as string[];
    if (rawKeys !== undefined && rawKeys !== null) {
      for (const k of rawKeys) {
        this.metrics.colorKeys.push(k);
      }
    }
    // 并行加载全部预染色图集（default + 16 色 × r/b，34 张）。
    const jobs: Promise<void>[] = [];
    for (const key of this.metrics.colorKeys) {
      jobs.push(this.loadPair(rm, key));
    }
    await Promise.all(jobs);
    hilog.info(LOG_DOMAIN, LOG_TAG,
      'atlas ready: %{public}d chars, cell %{public}dx%{public}d (x%{public}d)',
      this.metrics.count, this.metrics.cellWidth, this.metrics.cellHeight,
      this.metrics.scale);
  }

  // 加载某色的 regular+bold 两张图集；单张失败只告警不中断（ready 会挡住渲染）。
  private async loadPair(rm: resourceManager.ResourceManager, key: string): Promise<void> {
    const r = await this.loadBitmap(rm, `atlas/atlas-r-${key}.png`);
    this.atlases.set(key + '|r', r);
    const b = await this.loadBitmap(rm, `atlas/atlas-b-${key}.png`);
    this.atlases.set(key + '|b', b);
  }

  // 图集 PNG → PixelMap（image kit 路径；ArkUI ImageBitmap 无 onload 事件，
  // createPixelMap 的 Promise 天然给出解码完成时机，且 PixelMap 是合法 drawImage 源）。
  private async loadBitmap(rm: resourceManager.ResourceManager,
    path: string): Promise<image.PixelMap> {
    const raw = await rm.getRawFileContent(path);
    const source = image.createImageSource(raw.buffer);
    return await source.createPixelMap();
  }
}
