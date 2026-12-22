import { BusinessError } from '@kit.BasicServicesKit';
import { ConfigurationConstant } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { showToast } from '../common/Feedback';
import { Logger } from '../common/Logger';
import {
  AUTO_ARCHIVE_OPTIONS,
  DEFAULT_ESTIMATE_OPTIONS,
  HOME_VIEW_OPTIONS,
  parseBool,
  parseIntOrDefault,
  passcodeDigest,
  pickFromList,
  REMINDER_LEAD_OPTIONS,
  SettingKeys,
  THEME_DARK,
  THEME_LIGHT,
  THEME_OPTIONS,
  THEME_SYSTEM
} from '../common/AppSettings';
import { buildCsv } from '../common/ExportBuilder';
import { decodeBackup, encodeBackup } from '../common/BackupCodec';
import {
  calcDeviation,
  DeviationKind,
  DeviationResult,
  endOfDay,
  formatDateTime,
  startOfTomorrow
} from '../common/TimeUtil';
import { categoryText, durationText, priorityText, statusText } from '../model/TaskConstants';
import { RepeatRule, Task } from '../model/Task';
import { TaskDao } from '../data/TaskDao';
import { SettingPair, SettingsDao } from '../data/SettingsDao';

const TAG: string = 'SettingsPage';

function themeText(theme: string): Resource {
  if (theme === THEME_LIGHT) {
    return $r('app.string.theme_light');
  }
  if (theme === THEME_DARK) {
    return $r('app.string.theme_dark');
  }
  return $r('app.string.theme_system');
}

function autoArchiveText(days: number): Resource {
  if (days === 0) {
    return $r('app.string.auto_archive_same_day');
  }
  if (days === 1) {
    return $r('app.string.auto_archive_next_day');
  }
  if (days === 7) {
    return $r('app.string.auto_archive_week');
  }
  return $r('app.string.auto_archive_never');
}

function homeViewText(view: string): Resource {
  if (view === HOME_VIEW_OPTIONS[1]) {
    return $r('app.string.home_view_timeline');
  }
  if (view === HOME_VIEW_OPTIONS[2]) {
    return $r('app.string.home_view_board');
  }
  return $r('app.string.home_view_list');
}

function repeatExportText(rule: number): Resource {
  if (rule === RepeatRule.DAILY) {
    return $r('app.string.repeat_daily');
  }
  if (rule === RepeatRule.WEEKLY) {
    return $r('app.string.repeat_weekly');
  }
  if (rule === RepeatRule.MONTHLY) {
    return $r('app.string.repeat_monthly');
  }
  return $r('app.string.csv_repeat_none');
}

/**
 * 设置页（需求 五.1 / 五.2 / 五.3）：
 * 主题、新建任务默认耗时、到点自动开始、自动归档、开始提醒提前量、应用锁、CSV 导出、本地备份/恢复。
 */
@Component
export struct SettingsPage {
  /** 返回到首页时让其重新读取偏好（主题、自动开始、锁等） */
  onChanged: () => void = () => {};
  @State theme: string = THEME_SYSTEM;
  @State defaultEstimate: number = 0;
  @State autoStart: boolean = false;
  @State autoArchiveDays: number = -1;
  @State reminderLead: number = 5;
  @State homeView: string = HOME_VIEW_OPTIONS[0];
  @State lockHash: string = '';
  @State lockInput: string = '';
  /** 防止恢复设置回调晚于用户点击把刚选的值覆盖回去 */
  private loaded: boolean = false;

  aboutToAppear(): void {
    const keys: string[] = [
      SettingKeys.THEME, SettingKeys.DEFAULT_ESTIMATE, SettingKeys.AUTO_START,
      SettingKeys.AUTO_ARCHIVE_DAYS, SettingKeys.REMINDER_LEAD, SettingKeys.LOCK_HASH,
      SettingKeys.HOME_VIEW
    ];
    SettingsDao.getMany(keys)
      .then((v: string[]) => {
        this.theme = pickFromList<string>(v[0].length > 0 ? v[0] : THEME_SYSTEM,
          THEME_OPTIONS, THEME_SYSTEM);
        this.defaultEstimate = pickFromList<number>(parseIntOrDefault(v[1], 0),
          DEFAULT_ESTIMATE_OPTIONS, 0);
        this.autoStart = parseBool(v[2], false);
        this.autoArchiveDays = pickFromList<number>(parseIntOrDefault(v[3], -1),
          AUTO_ARCHIVE_OPTIONS, -1);
        this.reminderLead = pickFromList<number>(parseIntOrDefault(v[4], 5),
          REMINDER_LEAD_OPTIONS, 5);
        this.lockHash = v[5];
        this.homeView = pickFromList<string>(v[6].length > 0 ? v[6] : HOME_VIEW_OPTIONS[0],
          HOME_VIEW_OPTIONS, HOME_VIEW_OPTIONS[0]);
        this.loaded = true;
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `load settings failed: ${err.code} ${err.message}`);
      });
  }

  private save(key: string, value: string): void {
    SettingsDao.set(key, value)
      .then(() => {
        // 必须等写入完成再通知首页重读，否则首页会读到旧值（实测：切时间轴后首页仍是列表）
        this.onChanged();
      })
      .catch((err: BusinessError) => {
        Logger.error(TAG, `save setting ${key} failed: ${err.code} ${err.message}`);
        showToast(this.getUIContext(), $r('app.string.toast_save_failed'));
      });
  }

  /** 主题立即生效：系统跟随 / 浅色 / 深色 */
  private applyTheme(theme: string): void {
    try {
      const ctx = this.getUIContext().getHostContext();
      if (ctx === undefined) {
        return;
      }
      let mode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
      if (theme === THEME_LIGHT) {
        mode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
      } else if (theme === THEME_DARK) {
        mode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      }
      ctx.getApplicationContext().setColorMode(mode);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `setColorMode failed: ${e.code} ${e.message}`);
    }
  }

  private selectTheme(theme: string): void {
    this.theme = theme;
    this.save(SettingKeys.THEME, theme);
    this.applyTheme(theme);
  }

  private selectDefaultEstimate(minutes: number): void {
    this.defaultEstimate = minutes;
    this.save(SettingKeys.DEFAULT_ESTIMATE, minutes.toString());
  }

  private toggleAutoStart(): void {
    this.autoStart = !this.autoStart;
    this.save(SettingKeys.AUTO_START, this.autoStart ? '1' : '0');
    showToast(this.getUIContext(), this.autoStart
      ? $r('app.string.settings_auto_start_on') : $r('app.string.settings_auto_start_off'));
  }

  private selectAutoArchive(days: number): void {
    this.autoArchiveDays = days;
    this.save(SettingKeys.AUTO_ARCHIVE_DAYS, days.toString());
  }

  private selectReminderLead(minutes: number): void {
    this.reminderLead = minutes;
    this.save(SettingKeys.REMINDER_LEAD, minutes.toString());
  }

  private selectHomeView(view: string): void {
    this.homeView = view;
    this.save(SettingKeys.HOME_VIEW, view);
  }

  private isValidPasscode(raw: string): boolean {
    if (raw.length < 4 || raw.length > 6) {
      return false;
    }
    for (let i = 0; i < raw.length; i++) {
      const ch: string = raw.charAt(i);
      if (ch < '0' || ch > '9') {
        return false;
      }
    }
    return true;
  }

  private onSetLock(): void {
    if (!this.isValidPasscode(this.lockInput)) {
      showToast(this.getUIContext(), $r('app.string.error_lock_invalid'));
      return;
    }
    this.lockHash = passcodeDigest(this.lockInput);
    this.lockInput = '';
    this.save(SettingKeys.LOCK_HASH, this.lockHash);
    showToast(this.getUIContext(), $r('app.string.toast_lock_set'));
  }

  private onClearLock(): void {
    this.lockHash = '';
    this.lockInput = '';
    this.save(SettingKeys.LOCK_HASH, '');
    showToast(this.getUIContext(), $r('app.string.toast_lock_cleared'));
  }

  // ---------- 导出 / 备份 ----------

  private resolveString(res: Resource): string {
    try {
      const ctx = this.getUIContext().getHostContext();
      if (ctx === undefined) {
        return '';
      }
      return ctx.resourceManager.getStringSync(res.id);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.warn(TAG, `resolve string failed: ${e.code} ${e.message}`);
      return '';
    }
  }

  private async saveTextFile(fileName: string, content: string): Promise<boolean> {
    const ctx = this.getUIContext().getHostContext();
    if (ctx === undefined) {
      throw new Error('no host context');
    }
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
    const opt: picker.DocumentSaveOptions = { newFileNames: [fileName] };
    const uris: string[] = await docPicker.save(opt);
    if (uris.length === 0) {
      return false;
    }
    let file: fs.File | null = null;
    try {
      file = fs.openSync(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, content);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `write ${fileName} failed: ${e.code} ${e.message}`);
      throw e as Error;
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (err) {
          const e: BusinessError = err as BusinessError;
          Logger.warn(TAG, `close ${fileName} failed: ${e.code} ${e.message}`);
        }
      }
    }
    return true;
  }

  private async loadAllTasks(): Promise<Task[]> {
    const end: number = startOfTomorrow(Date.now());
    return await TaskDao.queryByRange(0, end);
  }

  private async onExportCsv(): Promise<void> {
    try {
      const tasks: Task[] = await this.loadAllTasks();
      if (tasks.length === 0) {
        showToast(this.getUIContext(), $r('app.string.toast_export_empty'));
        return;
      }
      const header: string[] = this.resolveString($r('app.string.csv_header')).split(',');
      const rows: string[][] = [];
      for (const t of tasks) {
        const d: DeviationResult = calcDeviation(t.estimatedMinutes, t.actualStartTime, t.actualEndTime);
        const hasNum: boolean = d.kind === DeviationKind.ACCURATE || d.kind === DeviationKind.OVER
          || d.kind === DeviationKind.UNDER;
        let repeatLabel: string = this.resolveString(repeatExportText(t.repeatRule));
        if (t.repeatRule !== RepeatRule.NONE && t.repeatEnd > 0) {
          repeatLabel += ' ' + formatDateTime(t.repeatEnd);
        }
        rows.push([
          t.title,
          this.resolveString(statusText(t.status)),
          this.resolveString(priorityText(t.priority)),
          this.resolveString(categoryText(t.categoryId)),
          t.estimatedMinutes.toString(),
          t.bufferMinutes.toString(),
          hasNum ? d.actualMinutes.toString() : '',
          hasNum ? d.diffMinutes.toString() : '',
          formatDateTime(t.createTime),
          t.planStartTime > 0 ? formatDateTime(t.planStartTime) : '',
          t.deadline > 0 ? formatDateTime(t.deadline) : '',
          t.deviationReason,
          repeatLabel
        ]);
      }
      const saved: boolean = await this.saveTextFile('dayer_tasks.csv', buildCsv(header, rows));
      if (saved) {
        showToast(this.getUIContext(), $r('app.string.toast_export_ok'));
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `export csv failed: ${e.code} ${e.message}`);
      showToast(this.getUIContext(), $r('app.string.toast_export_failed'));
    }
  }

  private async onExportBackup(): Promise<void> {
    try {
      const tasks: Task[] = await this.loadAllTasks();
      const saved: boolean = await this.saveTextFile('dayer_backup.txt', encodeBackup(tasks));
      if (saved) {
        showToast(this.getUIContext(), $r('app.string.backup_done'));
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `export backup failed: ${e.code} ${e.message}`);
      showToast(this.getUIContext(), $r('app.string.backup_failed'));
    }
  }

  private async onRestoreBackup(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext();
      if (ctx === undefined) {
        return;
      }
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      const opt: picker.DocumentSelectOptions = { maxSelectNumber: 1 };
      const uris: string[] = await docPicker.select(opt);
      if (uris.length === 0) {
        return;
      }
      const text: string = fs.readTextSync(uris[0]);
      const tasks: Task[] | null = decodeBackup(text);
      if (tasks === null) {
        showToast(this.getUIContext(), $r('app.string.backup_bad_file'));
        return;
      }
      for (const t of tasks) {
        await TaskDao.insert(t);
      }
      showToast(this.getUIContext(), $r('app.string.backup_restored', tasks.length));
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `restore backup failed: ${e.code} ${e.message}`);
      showToast(this.getUIContext(), $r('app.string.backup_failed'));
    }
  }

  // ---------- @Builder（全部无参，直接读 this.*） ----------

  @Builder
  ThemeChips() {
    Row() {
      ForEach(THEME_OPTIONS, (item: string) => {
        Text(themeText(item))
          .fontSize($r('app.float.font_caption'))
          .fontColor(this.theme === item ? $r('app.color.card_background') : $r('app.color.text_primary'))
          .backgroundColor(this.theme === item ? $r('app.color.accent') : $r('app.color.tag_background'))
          .borderRadius($r('app.float.radius_tag'))
          .padding({
            left: $r('app.float.spacing_medium'),
            right: $r('app.float.spacing_medium'),
            top: $r('app.float.spacing_small'),
            bottom: $r('app.float.spacing_small')
          })
          .margin({ right: $r('app.float.spacing_small') })
          .onClick(() => {
            this.selectTheme(item);
          })
      }, (item: string) => `theme-${item}`)
    }
    .width('100%')
  }

  @Builder
  DefaultEstimateChips() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(DEFAULT_ESTIMATE_OPTIONS, (item: number) => {
        Text(item === 0 ? $r('app.string.default_estimate_none') : durationText(item))
          .fontSize($r('app.float.font_caption'))
          .fontColor(this.defaultEstimate === item
            ? $r('app.color.card_background') : $r('app.color.text_primary'))
          .backgroundColor(this.defaultEstimate === item
            ? $r('app.color.accent') : $r('app.color.tag_background'))
          .borderRadius($r('app.float.radius_tag'))
          .padding({
            left: $r('app.float.spacing_medium'),
            right: $r('app.float.spacing_medium'),
            top: $r('app.float.spacing_small'),
            bottom: $r('app.float.spacing_small')
          })
          .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
          .onClick(() => {
            this.selectDefaultEstimate(item);
          })
      }, (item: number) => `default-est-${item}`)
    }
    .width('100%')
  }

  @Builder
  AutoStartToggle() {
    Row() {
      Text($r('app.string.settings_auto_start'))
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
      Text(this.autoStart ? $r('app.string.common_on') : $r('app.string.common_off'))
        .fontSize($r('app.float.font_caption'))
        .fontColor(this.autoStart ? $r('app.color.card_background') : $r('app.color.text_primary'))
        .backgroundColor(this.autoStart ? $r('app.color.accent') : $r('app.color.tag_background'))
        .borderRadius($r('app.float.radius_tag'))
        .padding({
          left: $r('app.float.spacing_medium'),
          right: $r('app.float.spacing_medium'),
          top: $r('app.float.spacing_small'),
          bottom: $r('app.float.spacing_small')
        })
        .onClick(() => {
          this.toggleAutoStart();
        })
    }
    .width('100%')
  }

  @Builder
  AutoArchiveChips() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(AUTO_ARCHIVE_OPTIONS, (item: number) => {
        Text(autoArchiveText(item))
          .fontSize($r('app.float.font_caption'))
          .fontColor(this.autoArchiveDays === item
            ? $r('app.color.card_background') : $r('app.color.text_primary'))
          .backgroundColor(this.autoArchiveDays === item
            ? $r('app.color.accent') : $r('app.color.tag_background'))
          .borderRadius($r('app.float.radius_tag'))
          .padding({
            left: $r('app.float.spacing_medium'),
            right: $r('app.float.spacing_medium'),
            top: $r('app.float.spacing_small'),
            bottom: $r('app.float.spacing_small')
          })
          .margin({ right: $r('app.float.spacing_small'), bottom: $r('app.float.spacing_small') })
          .onClick(() => {
            this.selectAutoArchive(item);
          })
      }, (item: number) => `archive-${item}`)
    }
    .width('100%')
  }

  @Builder
  ReminderLeadChips() {
    Row() {
      ForEach(REMINDER_LEAD_OPTIONS, (item: number) => {
        Text($r('app.string.reminder_lead_minutes', item))
          .fontSize($r('app.float.font_caption'))
          .fontColor(this.reminderLead === item
            ? $r('app.color.card_background') : $r('app.color.text_primary'))
          .backgroundColor(this.reminderLead === item
            ? $r('app.color.accent') : $r('app.color.tag_background'))
          .borderRadius($r('app.float.radius_tag'))
          .padding({
            left: $r('app.float.spacing_medium'),
            right: $r('app.float.spacing_medium'),
            top: $r('app.float.spacing_small'),
            bottom: $r('app.float.spacing_small')
          })
          .margin({ right: $r('app.float.spacing_small') })
          .onClick(() => {
            this.selectReminderLead(item);
          })
      }, (item: number) => `lead-${item}`)
    }
    .width('100%')
  }

  @Builder
  HomeViewChips() {
    Row() {
      ForEach(HOME_VIEW_OPTIONS, (item: string) => {
        Text(homeViewText(item))
          .fontSize($r('app.float.font_caption'))
          .fontColor(this.homeView === item
            ? $r('app.color.card_background') : $r('app.color.text_primary'))
          .backgroundColor(this.homeView === item
            ? $r('app.color.accent') : $r('app.color.tag_background'))
          .borderRadius($r('app.float.radius_tag'))
          .padding({
            left: $r('app.float.spacing_medium'),
            right: $r('app.float.spacing_medium'),
            top: $r('app.float.spacing_small'),
            bottom: $r('app.float.spacing_small')
          })
          .margin({ right: $r('app.float.spacing_small') })
          .onClick(() => {
            this.selectHomeView(item);
          })
      }, (item: string) => `homeview-${item}`)
    }
    .width('100%')
  }

  @Builder
  SectionTitle(label: Resource) {
    Text(label)
      .fontSize($r('app.float.font_caption'))
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .margin({ bottom: $r('app.float.spacing_small') })
  }

  build() {
    NavDestination() {
      Scroll() {
        Column() {
          Column() {
            this.SectionTitle($r('app.string.settings_section_appearance'))
            Text($r('app.string.settings_theme'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ bottom: $r('app.float.spacing_small') })
            this.ThemeChips()

            Text($r('app.string.settings_home_view'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ top: $r('app.float.spacing_medium'), bottom: $r('app.float.spacing_small') })
            this.HomeViewChips()
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: $r('app.float.spacing_large') })

          Column() {
            this.SectionTitle($r('app.string.settings_section_defaults'))

            Text($r('app.string.settings_default_estimate'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ bottom: $r('app.float.spacing_small') })
            this.DefaultEstimateChips()

            Column() {
              this.AutoStartToggle()
            }
            .width('100%')
            .margin({ top: $r('app.float.spacing_medium') })

            Text($r('app.string.settings_auto_archive'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ top: $r('app.float.spacing_medium'), bottom: $r('app.float.spacing_small') })
            this.AutoArchiveChips()

            Text($r('app.string.settings_reminder_lead'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ top: $r('app.float.spacing_medium'), bottom: $r('app.float.spacing_small') })
            this.ReminderLeadChips()
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: $r('app.float.spacing_large') })

          Column() {
            this.SectionTitle($r('app.string.settings_section_data'))

            Button($r('app.string.action_export_csv'))
              .width('100%')
              .height($r('app.float.height_button'))
              .margin({ bottom: $r('app.float.spacing_small') })
              .onClick(() => {
                this.onExportCsv();
              })

            Button($r('app.string.backup_export'))
              .width('100%')
              .height($r('app.float.height_button'))
              .backgroundColor($r('app.color.tag_background'))
              .fontColor($r('app.color.text_primary'))
              .margin({ bottom: $r('app.float.spacing_small') })
              .onClick(() => {
                this.onExportBackup();
              })

            Button($r('app.string.backup_restore'))
              .width('100%')
              .height($r('app.float.height_button'))
              .backgroundColor($r('app.color.tag_background'))
              .fontColor($r('app.color.text_primary'))
              .onClick(() => {
                this.onRestoreBackup();
              })
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: $r('app.float.spacing_large') })

          Column() {
            this.SectionTitle($r('app.string.settings_section_security'))

            if (this.lockHash.length > 0) {
              Text($r('app.string.settings_lock_clear'))
                .fontSize($r('app.float.font_caption'))
                .fontColor($r('app.color.deviation_over'))
                .onClick(() => {
                  this.onClearLock();
                })
            }

            TextInput({ text: this.lockInput, placeholder: $r('app.string.placeholder_lock_input') })
              .type(InputType.Password)
              .maxLength(6)
              .height($r('app.float.height_input'))
              .onChange((value: string) => {
                this.lockInput = value;
              })

            Button($r('app.string.settings_lock_set'))
              .width('100%')
              .height($r('app.float.height_button'))
              .margin({ top: $r('app.float.spacing_medium') })
              .onClick(() => {
                this.onSetLock();
              })
          }
          .width('100%')
          .padding($r('app.float.spacing_large'))
          .backgroundColor($r('app.color.card_background'))
          .borderRadius($r('app.float.radius_card'))
          .alignItems(HorizontalAlign.Start)
          .margin({ bottom: $r('app.float.spacing_xlarge') })
        }
        .width('100%')
        .padding($r('app.float.spacing_large'))
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.page_background'))
      .align(Alignment.Top)
    }
    .title($r('app.string.settings_title'))
  }
}
