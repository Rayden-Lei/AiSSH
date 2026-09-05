// 应用设置存取（preferences:settings.v1，架构文档 §5 存储分配表）。
// 渲染后端可插拔（TerminalView 按这里的值选择渲染组件）：
//   'text'   —— Text 组件渲染（默认，兼容兜底）
//   'canvas' —— Canvas 2D + 字形图集（rawfile/atlas/）
// GLES（XComponent surface + NDK EGL）留接口位：新增取值即可，UI 与存储无需变。
// 写法对齐 KnownHostsStore：懒打开、put+flush、错误折射 AppError。

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { AppError, ErrorOrigin } from '../core/errors/AppError';
import { ErrorCode } from '../core/errors/ErrorCode';
import { PrefKeys } from './PrefKeys';

// 终端渲染引擎取值（字面量 union，对齐 Host.AuthMethod 风格）。
export type RendererKind = 'text' | 'canvas';

export const RENDERER_TEXT: RendererKind = 'text';
export const RENDERER_CANVAS: RendererKind = 'canvas';

function isRendererKind(v: string): boolean {
  return v === 'text' || v === 'canvas';
}

export class AppSettings {
  private readonly context: common.Context;
  private prefs?: preferences.Preferences; // 懒打开，进程内复用

  constructor(context: common.Context) {
    this.context = context;
  }

  // 读渲染引擎；未设置/值非法返回默认 'text'（读失败同样回落默认，渲染不能因设置挂掉）。
  async getRenderer(): Promise<RendererKind> {
    const prefs = await this.ensurePrefs();
    try {
      const raw = await prefs.get(PrefKeys.TERMINAL_RENDERER, 'text') as string;
      return isRendererKind(raw) ? (raw as RendererKind) : 'text';
    } catch (e) {
      return 'text';
    }
  }

  async setRenderer(v: RendererKind): Promise<void> {
    const prefs = await this.ensurePrefs();
    try {
      await prefs.put(PrefKeys.TERMINAL_RENDERER, v);
      await prefs.flush();
    } catch (e) {
      const cause = e instanceof Error ? e : undefined;
      throw new AppError(ErrorCode.STORE_PREF_WRITE, ErrorOrigin.APP,
        '写入 ' + PrefKeys.TERMINAL_RENDERER + ' 失败', false, cause);
    }
  }

  private async ensurePrefs(): Promise<preferences.Preferences> {
    if (this.prefs === undefined) {
      try {
        this.prefs = await preferences.getPreferences(this.context, PrefKeys.SETTINGS_FILE);
      } catch (e) {
        const cause = e instanceof Error ? e : undefined;
        throw new AppError(ErrorCode.STORE_PREF_READ, ErrorOrigin.APP,
          '打开 preferences ' + PrefKeys.SETTINGS_FILE + ' 失败', false, cause);
      }
    }
    return this.prefs;
  }
}
