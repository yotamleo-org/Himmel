import { describe, test, expect, spyOn } from 'bun:test';
import { join } from 'node:path';
import { aggregateRows, deriveRestingHeartRate, deriveSleep } from './derive';
import { extractRows } from './shape';
import { MAPPINGS } from './table';

const FIXTURES_DIR = join(import.meta.dir, '../__fixtures__');

async function loadFixture(name: string): Promise<{ dataPoints?: unknown[] }> {
  return Bun.file(join(FIXTURES_DIR, `${name}.json`)).json();
}

const findByTypeId = (dataTypeId: string) =>
  MAPPINGS.find((mp) => mp.dataTypeId === dataTypeId)!;

describe('aggregateRows', () => {
  test('steps fixture — two different-day intervals stay as 2 rows (no cross-day merging)', async () => {
    const fixture = await loadFixture('steps');
    const mapping = findByTypeId('steps');
    const rows = extractRows(mapping, fixture);
    const agg = aggregateRows(mapping, rows);

    expect(agg.length).toBe(2);
    expect(agg.some((r) => r.date === '2026-06-28')).toBe(true);
    expect(agg.some((r) => r.date === '2026-06-27')).toBe(true);
    const jun28 = agg.find((r) => r.date === '2026-06-28')!;
    expect(jun28.value).toBe(1234);
    const jun27 = agg.find((r) => r.date === '2026-06-27')!;
    expect(jun27.value).toBe(876);
  });

  test('sum — same-day: 1000 + 500 = 1500 (integer, steps)', () => {
    const mapping = findByTypeId('steps');
    const rows = [
      {
        metric: 'steps',
        date: '2026-06-28',
        value: 1000,
        source: 'google-health:steps:HEALTH_CONNECT',
      },
      {
        metric: 'steps',
        date: '2026-06-28',
        value: 500,
        source: 'google-health:steps:HEALTH_CONNECT',
      },
    ];
    const agg = aggregateRows(mapping, rows);

    expect(agg.length).toBe(1);
    expect(agg[0].date).toBe('2026-06-28');
    expect(agg[0].value).toBe(1500);
    expect(Number.isInteger(agg[0].value)).toBe(true);
    expect(agg[0].metric).toBe('steps');
  });

  test('sum — cross-day isolation: same rows on different dates remain separate', () => {
    const mapping = findByTypeId('steps');
    const rows = [
      {
        metric: 'steps',
        date: '2026-06-27',
        value: 400,
        source: 'google-health:steps:HEALTH_CONNECT',
      },
      {
        metric: 'steps',
        date: '2026-06-28',
        value: 600,
        source: 'google-health:steps:HEALTH_CONNECT',
      },
    ];
    const agg = aggregateRows(mapping, rows);

    expect(agg.length).toBe(2);
    expect(agg.find((r) => r.date === '2026-06-27')!.value).toBe(400);
    expect(agg.find((r) => r.date === '2026-06-28')!.value).toBe(600);
  });

  test('mean — same-day: (30 + 50) / 2 = 40 (hrv_ms inline)', () => {
    const mapping = findByTypeId('heart-rate-variability');
    const rows = [
      {
        metric: 'hrv_ms',
        date: '2026-06-28',
        value: 30,
        source: 'google-health:heart-rate-variability:HEALTH_CONNECT',
      },
      {
        metric: 'hrv_ms',
        date: '2026-06-28',
        value: 50,
        source: 'google-health:heart-rate-variability:HEALTH_CONNECT',
      },
    ];
    const agg = aggregateRows(mapping, rows);

    expect(agg.length).toBe(1);
    expect(agg[0].value).toBe(40);
    expect(agg[0].metric).toBe('hrv_ms');
  });

  test('mean — single-point day: value unchanged', () => {
    const mapping = findByTypeId('heart-rate-variability');
    const rows = [
      {
        metric: 'hrv_ms',
        date: '2026-06-28',
        value: 35.5,
        source: 'google-health:heart-rate-variability:HEALTH_CONNECT',
      },
    ];
    const agg = aggregateRows(mapping, rows);

    expect(agg.length).toBe(1);
    expect(agg[0].value).toBe(35.5);
  });

  test('none — rows passed through unchanged (no collapsing)', () => {
    const mapping = findByTypeId('daily-resting-heart-rate');
    const rows = [
      {
        metric: 'daily_rhr_bpm',
        date: '2026-06-28',
        value: 65,
        source: 'google-health:daily-resting-heart-rate:FITBIT',
      },
    ];
    const agg = aggregateRows(mapping, rows);
    expect(agg).toEqual(rows);
  });

  test('last — same-date two readings: keeps lexicographically latest source', () => {
    const mapping = findByTypeId('weight');
    const rows = [
      {
        metric: 'weight_kg',
        date: '2026-06-28',
        value: 90.0,
        source: 'google-health:weight:FITBIT',
      },
      {
        metric: 'weight_kg',
        date: '2026-06-28',
        value: 91.0,
        source: 'google-health:weight:HEALTH_CONNECT',
      },
    ];
    const agg = aggregateRows(mapping, rows);

    expect(agg.length).toBe(1);
    expect(agg[0].value).toBe(91.0);
    expect(agg[0].source).toBe('google-health:weight:HEALTH_CONNECT');
  });

  test('last — same-date same-source: keeps last row in input order', () => {
    const mapping = findByTypeId('weight');
    const rows = [
      {
        metric: 'weight_kg',
        date: '2026-06-28',
        value: 90.0,
        source: 'google-health:weight:HEALTH_CONNECT',
      },
      {
        metric: 'weight_kg',
        date: '2026-06-28',
        value: 91.5,
        source: 'google-health:weight:HEALTH_CONNECT',
      },
    ];
    const agg = aggregateRows(mapping, rows);

    expect(agg.length).toBe(1);
    expect(agg[0].value).toBe(91.5);
  });

  test('empty input → []', () => {
    expect(aggregateRows(findByTypeId('steps'), [])).toEqual([]);
  });
});

describe('deriveRestingHeartRate', () => {
  test('heart-rate fixture: rhr near low end (5th pctile ≈ 59), integer, date 2026-06-28', async () => {
    const fixture = await loadFixture('heart-rate');
    const rows = deriveRestingHeartRate(fixture);

    expect(rows.length).toBe(1);
    expect(rows[0].metric).toBe('rhr_bpm');
    expect(rows[0].date).toBe('2026-06-28');
    expect(Number.isInteger(rows[0].value)).toBe(true);
    expect(rows[0].value).toBeGreaterThanOrEqual(58);
    expect(rows[0].value).toBeLessThanOrEqual(62);
    expect(rows[0].source).toBe('google-health:heart-rate:HEALTH_CONNECT');
  });

  test('single-sample day: rhr equals that sample (rounded)', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          heartRate: {
            sampleTime: {
              civilTime: { date: { year: 2026, month: 6, day: 28 } },
            },
            beatsPerMinute: '63',
          },
        },
      ],
    };
    const rows = deriveRestingHeartRate(fixture);
    expect(rows.length).toBe(1);
    expect(rows[0].value).toBe(63);
  });

  test('empty dataPoints → []', () => {
    expect(deriveRestingHeartRate({ dataPoints: [] })).toEqual([]);
    expect(deriveRestingHeartRate({})).toEqual([]);
  });

  test('multi-day samples: one row per day', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          heartRate: {
            sampleTime: {
              civilTime: { date: { year: 2026, month: 6, day: 27 } },
            },
            beatsPerMinute: '70',
          },
        },
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          heartRate: {
            sampleTime: {
              civilTime: { date: { year: 2026, month: 6, day: 28 } },
            },
            beatsPerMinute: '65',
          },
        },
      ],
    };
    const rows = deriveRestingHeartRate(fixture);
    expect(rows.length).toBe(2);
    expect(rows.some((r) => r.date === '2026-06-27')).toBe(true);
    expect(rows.some((r) => r.date === '2026-06-28')).toBe(true);
  });

  test('dataPoint with no typed payload field → skipped WITH a stderr warning', () => {
    const errSpy = spyOn(console, 'error');
    try {
      const rows = deriveRestingHeartRate({
        dataPoints: [{ name: 'heartRate', dataSource: { platform: 'HEALTH_CONNECT' } }],
      });
      expect(rows).toEqual([]);
      expect(errSpy).toHaveBeenCalledWith(
        '[google-health] heart-rate dataPoint 0: no typed payload field - skipped',
      );
    } finally {
      errSpy.mockRestore();
    }
  });
});

describe('deriveSleep', () => {
  test('dataPoint with no typed payload field → skipped WITH a warning (returned + stderr)', () => {
    const errSpy = spyOn(console, 'error');
    try {
      const { rows, warnings } = deriveSleep({
        dataPoints: [{ name: 'sleep', dataSource: { platform: 'HEALTH_CONNECT' } }],
      });
      expect(rows).toEqual([]);
      expect(warnings).toContainEqual({
        date: undefined,
        text: 'sleep dataPoint 0: no typed payload field - skipped',
      });
      expect(errSpy).toHaveBeenCalledWith(
        '[google-health] sleep dataPoint 0: no typed payload field - skipped',
      );
    } finally {
      errSpy.mockRestore();
    }
  });

  test('2026-06-28: main session 8h31m (sleep_in_bed_hours=8.5); nap excluded from main value', async () => {
    const fixture = await loadFixture('sleep');
    const { rows } = deriveSleep(fixture);

    const inBedRow = rows.find(
      (r) => r.metric === 'sleep_in_bed_hours' && r.date === '2026-06-28',
    );
    expect(inBedRow).toBeDefined();
    expect(inBedRow!.value).toBe(8.5);
  });

  test('2026-06-28: sleep_hours (asleep) < sleep_in_bed_hours (main session has AWAKE segment)', async () => {
    const fixture = await loadFixture('sleep');
    const { rows } = deriveSleep(fixture);

    const inBedRow = rows.find(
      (r) => r.metric === 'sleep_in_bed_hours' && r.date === '2026-06-28',
    )!;
    const asleepRow = rows.find((r) => r.metric === 'sleep_hours' && r.date === '2026-06-28');
    expect(asleepRow).toBeDefined();
    expect(asleepRow!.value).toBe(8.2);
    expect(asleepRow!.value).toBeLessThan(inBedRow.value);
  });

  test('midnight-cross session → date = 2026-06-27 (local end date, not start date)', async () => {
    const fixture = await loadFixture('sleep');
    const { rows } = deriveSleep(fixture);

    const inBedRow = rows.find(
      (r) => r.metric === 'sleep_in_bed_hours' && r.date === '2026-06-27',
    );
    expect(inBedRow).toBeDefined();
    expect(inBedRow!.value).toBe(7.0);
    expect(rows.some((r) => r.date === '2026-06-26')).toBe(false);
  });

  test('all emitted rows have correct metric, valid date, finite value, typed source', async () => {
    const fixture = await loadFixture('sleep');
    const { rows } = deriveSleep(fixture);

    expect(rows.length).toBe(4);
    for (const row of rows) {
      expect(row.metric).toMatch(/^sleep_(hours|in_bed_hours)$/);
      expect(row.date).toMatch(/^\d{4}-\d{2}-\d{2}$/);
      expect(typeof row.value).toBe('number');
      expect(Number.isFinite(row.value)).toBe(true);
      expect(row.source).toMatch(/^google-health:sleep:/);
    }
  });

  test('classic session (no stages) → sleep_in_bed_hours only, no sleep_hours row, no warning', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'IOS' },
          sleep: {
            interval: {
              startTime: '2018-03-01T23:00:00Z',
              startUtcOffset: '0s',
              endTime: '2018-03-02T07:00:00Z',
              endUtcOffset: '0s',
            },
          },
        },
      ],
    };
    const { rows, warnings } = deriveSleep(fixture);

    expect(rows.length).toBe(1);
    expect(rows[0].metric).toBe('sleep_in_bed_hours');
    expect(rows[0].value).toBe(8.0);
    expect(rows.some((r) => r.metric === 'sleep_hours')).toBe(false);
    expect(warnings).toEqual([]);
  });

  test('stages session → emits both sleep_hours (asleep) and sleep_in_bed_hours (span); clean → warnings []', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: '2026-01-01T22:00:00Z',
              startUtcOffset: '0s',
              endTime: '2026-01-02T06:00:00Z',
              endUtcOffset: '0s',
            },
            stages: [
              {
                startTime: '2026-01-01T22:00:00Z',
                endTime: '2026-01-01T22:30:00Z',
                type: 'AWAKE',
              },
              {
                startTime: '2026-01-01T22:30:00Z',
                endTime: '2026-01-02T06:00:00Z',
                type: 'LIGHT',
              },
            ],
          },
        },
      ],
    };
    const { rows, warnings } = deriveSleep(fixture);

    expect(rows.length).toBe(2);
    const inBedRow = rows.find((r) => r.metric === 'sleep_in_bed_hours')!;
    const asleepRow = rows.find((r) => r.metric === 'sleep_hours')!;
    expect(inBedRow.value).toBe(8.0);
    expect(asleepRow.value).toBe(7.5);
    expect(warnings).toEqual([]);
  });

  test('all-AWAKE stages session → sleep_in_bed_hours only, no sleep_hours row (asleep sum is 0)', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: '2026-01-01T22:00:00Z',
              startUtcOffset: '0s',
              endTime: '2026-01-02T06:00:00Z',
              endUtcOffset: '0s',
            },
            stages: [
              {
                startTime: '2026-01-01T22:00:00Z',
                endTime: '2026-01-02T06:00:00Z',
                type: 'AWAKE',
              },
            ],
          },
        },
      ],
    };
    const { rows } = deriveSleep(fixture);

    expect(rows.length).toBe(1);
    expect(rows[0].metric).toBe('sleep_in_bed_hours');
    expect(rows[0].value).toBe(8.0);
    expect(rows.some((r) => r.metric === 'sleep_hours')).toBe(false);
  });

  test('malformed non-AWAKE stage timestamps → degraded: sleep_in_bed_hours only, no sleep_hours row', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: '2026-01-01T22:00:00Z',
              startUtcOffset: '0s',
              endTime: '2026-01-02T06:00:00Z',
              endUtcOffset: '0s',
            },
            stages: [
              {
                startTime: '2026-01-01T22:00:00Z',
                endTime: '2026-01-02T02:00:00Z',
                type: 'LIGHT',
              },
              {
                startTime: 'not-a-timestamp',
                endTime: 'also-garbage',
                type: 'DEEP',
              },
            ],
          },
        },
      ],
    };
    const degradedText = 'sleep 2026-01-02: malformed stage timestamps - sleep_hours omitted (degraded stage data)';
    const errSpy = spyOn(console, 'error');
    try {
      const { rows, warnings } = deriveSleep(fixture);

      expect(rows.length).toBe(1);
      expect(rows[0].metric).toBe('sleep_in_bed_hours');
      expect(rows[0].value).toBe(8.0);
      expect(rows.some((r) => r.metric === 'sleep_hours')).toBe(false);
      expect(warnings.map((w) => w.text)).toContain(degradedText);
      expect(errSpy).toHaveBeenCalledWith(`[google-health] ${degradedText}`);
    } finally {
      errSpy.mockRestore();
    }
  });

  test('malformed AWAKE stage timestamps do NOT degrade (AWAKE never enters the sum) → both rows', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: '2026-01-01T22:00:00Z',
              startUtcOffset: '0s',
              endTime: '2026-01-02T06:00:00Z',
              endUtcOffset: '0s',
            },
            stages: [
              {
                startTime: 'garbage',
                endTime: 'garbage',
                type: 'AWAKE',
              },
              {
                startTime: '2026-01-01T22:00:00Z',
                endTime: '2026-01-02T06:00:00Z',
                type: 'LIGHT',
              },
            ],
          },
        },
      ],
    };
    const { rows } = deriveSleep(fixture);

    expect(rows.length).toBe(2);
    const inBedRow = rows.find((r) => r.metric === 'sleep_in_bed_hours')!;
    const asleepRow = rows.find((r) => r.metric === 'sleep_hours')!;
    expect(inBedRow.value).toBe(8.0);
    expect(asleepRow.value).toBe(8.0);
  });

  test('dataPoint whose interval lacks endTime → dropped, no rows, exact warning', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: '2026-01-01T22:00:00Z',
            },
          },
        },
      ],
    };
    const { rows, warnings } = deriveSleep(fixture);

    expect(rows).toEqual([]);
    expect(warnings).toContainEqual({
      date: undefined,
      text: 'sleep dataPoint 0: missing interval startTime/endTime - session dropped',
    });
  });

  test('REGRESSION: TWO sessions both missing intervals → two DISTINCT warnings (indices differ) (CR round 4)', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: { interval: { startTime: '2026-01-01T22:00:00Z' } },
        },
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: { interval: { startTime: '2026-01-03T22:00:00Z' } },
        },
      ],
    };
    const { rows, warnings } = deriveSleep(fixture);

    expect(rows).toEqual([]);
    expect(warnings.map((w) => w.text)).toEqual([
      'sleep dataPoint 0: missing interval startTime/endTime - session dropped',
      'sleep dataPoint 1: missing interval startTime/endTime - session dropped',
    ]);
    expect(new Set(warnings.map((w) => w.text)).size).toBe(2);
  });

  test('garbage endTime alongside endUtcOffset → UNDATED unparseable warning, no NaN embedded (CR round 4)', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: '2026-01-01T22:00:00Z',
              endTime: 'garbage-end',
              endUtcOffset: '7200s',
            },
          },
        },
      ],
    };
    const { rows, warnings } = deriveSleep(fixture);

    expect(rows).toEqual([]);
    expect(warnings).toContainEqual({
      date: undefined,
      text: 'sleep dataPoint 0: unparseable interval start/end - session dropped',
    });
    expect(warnings.some((w) => w.text.includes('NaN'))).toBe(false);
  });

  test('dataPoint missing startTime but WITH civilEndTime → dropped, warning carries the date (CR round 2)', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              endTime: '2026-01-02T06:00:00Z',
              civilEndTime: { date: { year: 2026, month: 1, day: 2 } },
            },
          },
        },
      ],
    };
    const { rows, warnings } = deriveSleep(fixture);

    expect(rows).toEqual([]);
    expect(warnings).toContainEqual({
      date: '2026-01-02',
      text: 'sleep dataPoint 0 (2026-01-02): missing interval startTime/endTime - session dropped',
    });
  });

  test('session with no civilEndTime and no endUtcOffset → dropped, no rows, exact warning', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: '2026-01-01T22:00:00Z',
              endTime: '2026-01-02T06:00:00Z',
            },
          },
        },
      ],
    };
    const { rows, warnings } = deriveSleep(fixture);

    expect(rows).toEqual([]);
    expect(warnings).toContainEqual({
      date: undefined,
      text: 'sleep dataPoint 0 ending 2026-01-02T06:00:00Z: no civilEndTime and no endUtcOffset - session dropped',
    });
  });

  test('session with unparseable interval start/end → dropped, no rows, exact warning', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: 'garbage',
              endTime: 'also-garbage',
              civilEndTime: { date: { year: 2026, month: 1, day: 2 } },
            },
          },
        },
      ],
    };
    const { rows, warnings } = deriveSleep(fixture);

    expect(rows).toEqual([]);
    expect(warnings).toContainEqual({
      date: '2026-01-02',
      text: 'sleep dataPoint 0 (2026-01-02): unparseable interval start/end - session dropped',
    });
  });

  test('non-array "stages" field → sleep_in_bed_hours only, no sleep_hours, exact warning', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: '2026-01-01T22:00:00Z',
              startUtcOffset: '0s',
              endTime: '2026-01-02T06:00:00Z',
              endUtcOffset: '0s',
            },
            stages: 'not-an-array',
          },
        },
      ],
    };
    const { rows, warnings } = deriveSleep(fixture);

    expect(rows.length).toBe(1);
    expect(rows[0].metric).toBe('sleep_in_bed_hours');
    expect(rows[0].value).toBe(8.0);
    expect(rows.some((r) => r.metric === 'sleep_hours')).toBe(false);
    expect(warnings).toContainEqual({
      date: '2026-01-02',
      text: 'sleep 2026-01-02: non-array "stages" field - treated as stage-less (sleep_hours unavailable)',
    });
  });

  test('null and object-shaped "stages" fields follow the same malformed-stage path', () => {
    for (const stages of [null, {}]) {
      const fixture = {
        dataPoints: [
          {
            dataSource: { platform: 'HEALTH_CONNECT' },
            sleep: {
              interval: {
                startTime: '2026-01-01T22:00:00Z',
                startUtcOffset: '0s',
                endTime: '2026-01-02T06:00:00Z',
                endUtcOffset: '0s',
              },
              stages,
            },
          },
        ],
      };
      const { rows, warnings } = deriveSleep(fixture);
      expect(rows.map((r) => r.metric)).toEqual(['sleep_in_bed_hours']);
      expect(warnings).toEqual([{
        date: '2026-01-02',
        text: 'sleep 2026-01-02: non-array "stages" field - treated as stage-less (sleep_hours unavailable)',
      }]);
    }
  });

  test('REGRESSION: malformed non-array stages on a shorter NAP session does not warn (main session wins) — HIMMEL-794 Fix B / codex-adv-2', () => {
    const fixture = {
      dataPoints: [
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: '2026-01-01T22:00:00Z',
              startUtcOffset: '0s',
              endTime: '2026-01-02T06:00:00Z',
              endUtcOffset: '0s',
            },
            stages: [
              { startTime: '2026-01-01T22:00:00Z', endTime: '2026-01-02T06:00:00Z', type: 'LIGHT' },
            ],
          },
        },
        {
          dataSource: { platform: 'HEALTH_CONNECT' },
          sleep: {
            interval: {
              startTime: '2026-01-02T14:00:00Z',
              startUtcOffset: '0s',
              endTime: '2026-01-02T14:40:00Z',
              endUtcOffset: '0s',
            },
            stages: 'not-an-array',
          },
        },
      ],
    };
    const { rows, warnings } = deriveSleep(fixture);

    const asleepRow = rows.find((r) => r.metric === 'sleep_hours' && r.date === '2026-01-02');
    expect(asleepRow).toBeDefined();
    expect(asleepRow!.value).toBe(8.0);
    expect(warnings.some((w) => w.text.includes('non-array "stages"'))).toBe(false);
  });

  test('empty dataPoints → { rows: [], warnings: [] }', () => {
    expect(deriveSleep({ dataPoints: [] })).toEqual({ rows: [], warnings: [] });
    expect(deriveSleep({})).toEqual({ rows: [], warnings: [] });
  });
});
