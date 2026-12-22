import { describe, it, expect } from '@ohos/hypium';
import { BACKUP_HEADER, decodeBackup, encodeBackup } from '../main/ets/common/BackupCodec';
import { RepeatRule, Task, TaskStatus } from '../main/ets/model/Task';

function sample(): Task {
  const t: Task = new Task();
  t.title = '写\n周报';
  t.detail = '带\t制表符, 逗号和"引号"';
  t.estimatedMinutes = 60;
  t.bufferMinutes = 10;
  t.priority = 2;
  t.categoryId = 1;
  t.status = TaskStatus.COMPLETED;
  t.createTime = 1700000000000;
  t.planStartTime = 1700000100000;
  t.deadline = 1700003600000;
  t.actualStartTime = 1700000200000;
  t.actualEndTime = 1700003000000;
  t.deviationReason = '拖延了';
  t.pinned = true;
  t.starred = true;
  t.archived = false;
  t.repeatRule = RepeatRule.WEEKLY;
  t.repeatEnd = 1700600000000;
  t.procrastinateMinutes = 15;
  t.procrastinateReason = '刷手机';
  t.sortOrder = 3;
  return t;
}

export default function backupCodecTest() {
  describe('BackupCodec', () => {

    it('round_trips_all_fields_including_special_characters', 0, () => {
      const text: string = encodeBackup([sample()]);
      expect(text.indexOf(BACKUP_HEADER) === 0).assertTrue();
      const out: Task[] | null = decodeBackup(text);
      expect(out !== null).assertTrue();
      if (out !== null) {
        expect(out.length).assertEqual(1);
        const t: Task = out[0];
        expect(t.title).assertEqual('写\n周报');
        expect(t.detail).assertEqual('带\t制表符, 逗号和"引号"');
        expect(t.estimatedMinutes).assertEqual(60);
        expect(t.bufferMinutes).assertEqual(10);
        expect(t.priority).assertEqual(2);
        expect(t.categoryId).assertEqual(1);
        expect(t.status).assertEqual(TaskStatus.COMPLETED);
        expect(t.createTime).assertEqual(1700000000000);
        expect(t.planStartTime).assertEqual(1700000100000);
        expect(t.deadline).assertEqual(1700003600000);
        expect(t.actualStartTime).assertEqual(1700000200000);
        expect(t.actualEndTime).assertEqual(1700003000000);
        expect(t.deviationReason).assertEqual('拖延了');
        expect(t.pinned).assertTrue();
        expect(t.starred).assertTrue();
        expect(t.archived).assertFalse();
        expect(t.repeatRule).assertEqual(RepeatRule.WEEKLY);
        expect(t.repeatEnd).assertEqual(1700600000000);
        expect(t.procrastinateMinutes).assertEqual(15);
        expect(t.procrastinateReason).assertEqual('刷手机');
        expect(t.sortOrder).assertEqual(3);
      }
    });

    it('empty_backup_round_trips_to_empty_list', 0, () => {
      const out: Task[] | null = decodeBackup(encodeBackup([]));
      expect(out !== null).assertTrue();
      if (out !== null) {
        expect(out.length).assertEqual(0);
      }
    });

    it('rejects_bad_header_wrong_column_count_and_bad_numbers', 0, () => {
      const r1: Task[] | null = decodeBackup('');
      expect(r1 === null).assertTrue();
      const r2: Task[] | null = decodeBackup('WRONG\n');
      expect(r2 === null).assertTrue();
      const r3: Task[] | null = decodeBackup(BACKUP_HEADER + '\n标题\t只有两列\n');
      expect(r3 === null).assertTrue();

      const good: string = encodeBackup([sample()]);
      const lines: string[] = good.split('\n');
      const fields: string[] = lines[1].split('\t');
      fields[2] = 'abc';
      const r4: Task[] | null = decodeBackup(BACKUP_HEADER + '\n' + fields.join('\t'));
      expect(r4 === null).assertTrue();
    });
  });
}
