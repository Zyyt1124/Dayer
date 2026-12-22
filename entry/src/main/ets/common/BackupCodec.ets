import { Task } from '../model/Task';

/**
 * 本地备份的文本编码（需求 五.3 本地数据备份）。
 * 纯函数、不 import @kit：一行一个任务，字段用 \t 分隔，每个字段先 encodeURIComponent，
 * 因此备注里的换行/逗号/制表符都不会破坏格式。首行固定为格式版本号。
 *
 * 只备份任务本体（含全部扩展字段）；自定义标签与设置属于设备偏好，不随任务迁移。
 */
export const BACKUP_HEADER: string = 'DAYER_BACKUP_V1';
const SEP: string = '\t';
const FIELD_COUNT: number = 21;

function enc(value: string): string {
  return encodeURIComponent(value);
}

function dec(value: string): string {
  return decodeURIComponent(value);
}

export function encodeBackup(tasks: Task[]): string {
  const lines: string[] = [BACKUP_HEADER];
  for (const t of tasks) {
    const fields: string[] = [
      t.title, t.detail, t.estimatedMinutes.toString(), t.priority.toString(),
      t.categoryId.toString(), t.status.toString(), t.createTime.toString(),
      t.planStartTime.toString(), t.deadline.toString(), t.actualStartTime.toString(),
      t.actualEndTime.toString(), t.deviationReason, t.bufferMinutes.toString(),
      t.pinned ? '1' : '0', t.starred ? '1' : '0', t.archived ? '1' : '0',
      t.repeatRule.toString(), t.repeatEnd.toString(),
      t.procrastinateMinutes.toString(), t.procrastinateReason, t.sortOrder.toString()
    ];
    const encoded: string[] = [];
    for (const f of fields) {
      encoded.push(enc(f));
    }
    lines.push(encoded.join(SEP));
  }
  return lines.join('\n');
}

function num(raw: string, fallback: number): number {
  const n: number = Number.parseInt(raw, 10);
  return Number.isNaN(n) ? fallback : n;
}

/**
 * 解析备份文本。格式不对（缺头、列数不符、数字坏掉）一律返回 null，不猜不改。
 * id 不保留（恢复是新增行，由数据库分配新 id）。
 */
export function decodeBackup(text: string): Task[] | null {
  const normalized: string = text.indexOf('\r\n') >= 0 ? text.split('\r\n').join('\n') : text;
  const lines: string[] = normalized.split('\n');
  if (lines.length === 0 || lines[0].trim() !== BACKUP_HEADER) {
    return null;
  }
  const out: Task[] = [];
  for (let i = 1; i < lines.length; i++) {
    const line: string = lines[i];
    if (line.length === 0) {
      continue;
    }
    const parts: string[] = line.split(SEP);
    if (parts.length !== FIELD_COUNT) {
      return null;
    }
    let fields: string[] = [];
    try {
      for (const p of parts) {
        fields.push(dec(p));
      }
    } catch (err) {
      return null;
    }
    const t: Task = new Task();
    t.title = fields[0];
    t.detail = fields[1];
    t.estimatedMinutes = num(fields[2], -1);
    t.priority = num(fields[3], -1);
    t.categoryId = num(fields[4], -1);
    t.status = num(fields[5], -1);
    t.createTime = num(fields[6], -1);
    t.planStartTime = num(fields[7], -1);
    t.deadline = num(fields[8], -1);
    t.actualStartTime = num(fields[9], -1);
    t.actualEndTime = num(fields[10], -1);
    t.deviationReason = fields[11];
    t.bufferMinutes = num(fields[12], -1);
    t.pinned = fields[13] === '1';
    t.starred = fields[14] === '1';
    t.archived = fields[15] === '1';
    t.repeatRule = num(fields[16], -1);
    t.repeatEnd = num(fields[17], -1);
    t.procrastinateMinutes = num(fields[18], -1);
    t.procrastinateReason = fields[19];
    t.sortOrder = num(fields[20], -1);
    if (t.title.length === 0 || t.estimatedMinutes < 0 || t.priority < 0 || t.categoryId < 0
      || t.status < 0 || t.createTime < 0 || t.planStartTime < 0 || t.deadline < 0
      || t.actualStartTime < 0 || t.actualEndTime < 0 || t.bufferMinutes < 0
      || t.repeatRule < 0 || t.repeatEnd < 0 || t.procrastinateMinutes < 0 || t.sortOrder < 0) {
      return null;
    }
    out.push(t);
  }
  return out;
}
