/**
 * 设置项的键名、可选值与纯解析函数。
 * 不 import @kit、不用 $r —— 可与其余纯逻辑一起被本地单测覆盖。
 */

export class SettingKeys {
  static readonly THEME: string = 'theme';
  static readonly DEFAULT_ESTIMATE: string = 'default_estimate';
  static readonly AUTO_START: string = 'auto_start';
  static readonly AUTO_ARCHIVE_DAYS: string = 'auto_archive_days';
  static readonly REMINDER_LEAD: string = 'reminder_lead';
  static readonly HOME_VIEW: string = 'home_view';
  static readonly LOCK_HASH: string = 'lock_hash';
  /** 首次启动隐私政策同意标记：'1' 已同意 */
  static readonly PRIVACY_AGREED: string = 'privacy_agreed';
  /** 首次启动功能介绍是否已看过：'1' 已看 */
  static readonly WELCOME_SEEN: string = 'welcome_seen';
  // 草稿：新建任务页的各个字段，全部带 draft_ 前缀
  static readonly DRAFT_ACTIVE: string = 'draft_active';
  static readonly DRAFT_TITLE: string = 'draft_title';
  static readonly DRAFT_DETAIL: string = 'draft_detail';
  static readonly DRAFT_ESTIMATED: string = 'draft_estimated';
  static readonly DRAFT_PRIORITY: string = 'draft_priority';
  static readonly DRAFT_CATEGORY: string = 'draft_category';
  static readonly DRAFT_DEADLINE: string = 'draft_deadline';
  static readonly DRAFT_BUFFER: string = 'draft_buffer';
  static readonly DRAFT_PLAN_START: string = 'draft_plan_start';
  static readonly DRAFT_REPEAT_RULE: string = 'draft_repeat_rule';
  static readonly DRAFT_REPEAT_END: string = 'draft_repeat_end';
  static readonly DRAFT_TAGS: string = 'draft_tags';
}

export const THEME_SYSTEM: string = 'system';
export const THEME_LIGHT: string = 'light';
export const THEME_DARK: string = 'dark';

/** 主题三档，顺序对应设置页的 chip */
export const THEME_OPTIONS: string[] = [THEME_SYSTEM, THEME_LIGHT, THEME_DARK];

/** 新建任务默认耗时预设（分钟），0 = 不预设 */
export const DEFAULT_ESTIMATE_OPTIONS: number[] = [0, 15, 30, 45, 60];

/** 自动归档：-1 = 永不；0 = 完成当日（立即）；1 = 次日；7 = 一周后 */
export const AUTO_ARCHIVE_OPTIONS: number[] = [-1, 0, 1, 7];

/** 开始提醒提前量（分钟） */
export const REMINDER_LEAD_OPTIONS: number[] = [5, 10, 30];

export const HOME_VIEW_LIST: string = 'list';
export const HOME_VIEW_TIMELINE: string = 'timeline';
export const HOME_VIEW_BOARD: string = 'board';
export const HOME_VIEW_OPTIONS: string[] = [HOME_VIEW_LIST, HOME_VIEW_TIMELINE, HOME_VIEW_BOARD];

export function parseIntOrDefault(raw: string, fallback: number): number {
  if (raw.length === 0) {
    return fallback;
  }
  const parsed: number = Number.parseInt(raw, 10);
  return Number.isNaN(parsed) ? fallback : parsed;
}

export function parseBool(raw: string, fallback: boolean): boolean {
  if (raw === '1' || raw === 'true') {
    return true;
  }
  if (raw === '0' || raw === 'false') {
    return false;
  }
  return fallback;
}

/**
 * 把任意设置值夹到候选列表内；不在列表里就返回 fallback（防止手工改库或旧版本残留值）。
 */
export function pickFromList<T>(value: T, options: T[], fallback: T): T {
  for (const opt of options) {
    if (opt === value) {
      return value;
    }
  }
  return fallback;
}

/**
 * 本地锁屏口令的摘要（FNV-1a 32 位，输出 8 位十六进制）。
 *
 * ⚠️ 这不是密码学哈希，只用于「本地应用锁」防止旁人随手打开；
 * 真正防提取需要接入系统级的安全存储与生物认证。刻意做成纯函数以便单测确定性。
 */
export function passcodeDigest(passcode: string): string {
  let hash: number = 0x811c9dc5;
  for (let i = 0; i < passcode.length; i++) {
    hash ^= passcode.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  let hex: string = hash.toString(16);
  while (hex.length < 8) {
    hex = '0' + hex;
  }
  return hex;
}
