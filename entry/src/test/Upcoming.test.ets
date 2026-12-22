import { describe, it, expect } from '@ohos/hypium';
import { nextUpcoming, UpcomingInfo, UpcomingKind } from '../main/ets/common/Upcoming';
import { Task, TaskStatus } from '../main/ets/model/Task';

const MINUTE: number = 60000;
const NOW: number = 1700000000000;

function pending(id: number): Task {
  const t: Task = new Task();
  t.id = id;
  t.title = `t${id}`;
  t.status = TaskStatus.NOT_STARTED;
  return t;
}

export default function upcomingTest() {
  describe('Upcoming', () => {

    it('returns_null_when_nothing_due', 0, () => {
      const t: Task = pending(1);
      t.planStartTime = NOW + 60 * MINUTE;
      expect(nextUpcoming([t], NOW, 10) === null).assertTrue();
    });

    it('picks_a_start_within_lead_minutes', 0, () => {
      const t: Task = pending(1);
      t.planStartTime = NOW + 3 * MINUTE + 1000;
      const info: UpcomingInfo | null = nextUpcoming([t], NOW, 10);
      expect(info !== null).assertTrue();
      if (info !== null) {
        expect(info.kind).assertEqual(UpcomingKind.START);
        expect(info.task.id).assertEqual(1);
        expect(info.minutesLeft).assertEqual(4);
      }
    });

    it('respects_the_lead_window_boundary', 0, () => {
      const t: Task = pending(1);
      t.planStartTime = NOW + 10 * MINUTE;
      expect(nextUpcoming([t], NOW, 10) !== null).assertTrue();
      t.planStartTime = NOW + 10 * MINUTE + 1;
      expect(nextUpcoming([t], NOW, 10) === null).assertTrue();
      t.planStartTime = NOW + 10 * MINUTE;
      expect(nextUpcoming([t], NOW, 0) === null).assertTrue();
    });

    it('deadline_within_60_minutes_is_reported_even_if_in_progress', 0, () => {
      const t: Task = pending(1);
      t.status = TaskStatus.IN_PROGRESS;
      t.deadline = NOW + 30 * MINUTE;
      const info: UpcomingInfo | null = nextUpcoming([t], NOW, 10);
      expect(info !== null).assertTrue();
      if (info !== null) {
        expect(info.kind).assertEqual(UpcomingKind.DEADLINE);
        expect(info.minutesLeft).assertEqual(30);
      }
    });

    it('ignores_completed_unfinished_archived_and_past_deadline', 0, () => {
      const done: Task = pending(1);
      done.status = TaskStatus.COMPLETED;
      done.deadline = NOW + 10 * MINUTE;
      const archived: Task = pending(2);
      archived.archived = true;
      archived.deadline = NOW + 10 * MINUTE;
      const past: Task = pending(3);
      past.deadline = NOW - MINUTE;
      const unfinished: Task = pending(4);
      unfinished.status = TaskStatus.UNFINISHED;
      unfinished.deadline = NOW + 5 * MINUTE;
      expect(nextUpcoming([done, archived, past, unfinished], NOW, 10) === null).assertTrue();
    });

    it('prefers_the_sooner_of_start_and_deadline', 0, () => {
      const a: Task = pending(1);
      a.planStartTime = NOW + 8 * MINUTE;
      const b: Task = pending(2);
      b.deadline = NOW + 2 * MINUTE;
      const info: UpcomingInfo | null = nextUpcoming([a, b], NOW, 10);
      expect(info !== null).assertTrue();
      if (info !== null) {
        expect(info.task.id).assertEqual(2);
        expect(info.kind).assertEqual(UpcomingKind.DEADLINE);
      }
    });
  });
}
