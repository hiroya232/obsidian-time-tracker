import { STATUS_COMPLETED, STATUS_IN_PROGRESS, STATUS_PAUSED } from './status';

export interface TimeTrackerSettings {
  logFilePath: string;
  targetFolder: string;
  actualHoursProperty: string;
  statusProperty: string;
  statusInProgress: string;
  statusPaused: string;
  statusCompleted: string;
  startDateProperty: string;
  completeDateProperty: string;
  dailyMinutesEnabled: boolean;
  dailyMinutesProperty: string;
  openLogInSourceMode: boolean;
}

export const DEFAULT_SETTINGS: TimeTrackerSettings = {
  logFilePath: 'time-log.md',
  targetFolder: '_Tasks/',
  actualHoursProperty: 'actual_workload',
  statusProperty: 'task_status',
  statusInProgress: STATUS_IN_PROGRESS,
  statusPaused: STATUS_PAUSED,
  statusCompleted: STATUS_COMPLETED,
  startDateProperty: 'start_date',
  completeDateProperty: 'completion_date',
  dailyMinutesEnabled: true,
  dailyMinutesProperty: 'daily_minutes',
  openLogInSourceMode: true,
};
