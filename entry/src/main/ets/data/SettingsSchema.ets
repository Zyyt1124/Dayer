/**
 * 通用键值设置表。主题偏好、默认耗时、自动开始、自动归档、草稿、锁屏口令都存这里。
 *
 * 用一行一个 key 的表而不是 Preferences：本工程已有 RdbStore 与单测友好的纯 SQL 配置，
 * 再引一套异步 API 只会多一套初始化竞态；key/value 表也方便备份导出。
 *
 * ⚠️ 禁止 import 任何 @kit 模块（Migration 被本地单测 import）。
 */
export const TABLE_SETTING: string = 'dayer_setting';

export class SettingCol {
  static readonly KEY: string = 'key';
  static readonly VALUE: string = 'value';
}

export const CREATE_SETTING_SQL: string =
  `CREATE TABLE IF NOT EXISTS ${TABLE_SETTING} (` +
    `${SettingCol.KEY} TEXT PRIMARY KEY, ` +
    `${SettingCol.VALUE} TEXT NOT NULL DEFAULT ''` +
  `)`;

/** 设置键名常量（字符串字面量集中在 AppSettings.ets，这里只放表结构） */
