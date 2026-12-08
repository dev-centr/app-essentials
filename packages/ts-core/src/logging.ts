import { appendFileSync, existsSync, mkdirSync, readFileSync, renameSync, statSync, unlinkSync } from 'node:fs';
import path from 'node:path';
import { redactText } from './redaction.js';

export type LogLevel = 'debug' | 'info' | 'warn' | 'error';

export interface RotatingLoggerOptions {
  appId: string;
  appName: string;
  version: string;
  buildId: string;
  triplet: string;
  installChannel: string;
  logsDir: string;
  maxBytes?: number;
  maxBackups?: number;
  maxBreadcrumbs?: number;
  verbose?: boolean;
}

export class RotatingLogger {
  readonly logFilePath: string;
  readonly logsDir: string;
  private verbose: boolean;
  private readonly maxBytes: number;
  private readonly maxBackups: number;
  private readonly maxBreadcrumbs: number;
  private readonly breadcrumbs: string[] = [];

  constructor(opts: RotatingLoggerOptions) {
    this.logsDir = opts.logsDir;
    this.logFilePath = path.join(this.logsDir, `${opts.appId}.log`);
    this.maxBytes = opts.maxBytes ?? 5 * 1024 * 1024;
    this.maxBackups = opts.maxBackups ?? 4;
    this.maxBreadcrumbs = opts.maxBreadcrumbs ?? 40;
    this.verbose = Boolean(opts.verbose);
    mkdirSync(this.logsDir, { recursive: true });
    this.log(
      'info',
      `=== ${opts.appName} v${opts.version.replace(/^v/, '')} (build=${opts.buildId}, target=${opts.triplet}, channel=${opts.installChannel}) ===`,
    );
  }

  isVerbose(): boolean {
    return this.verbose;
  }

  setVerbose(enabled: boolean): void {
    this.verbose = enabled;
    this.log('info', `Verbose debug logging ${enabled ? 'enabled' : 'disabled'}`);
  }

  log(level: LogLevel, message: string): void {
    if (level === 'debug' && !this.verbose) return;
    const stamp = new Date().toISOString();
    const safeMsg = redactText(message).replace(/\r?\n/g, ' | ');
    const line = `${stamp} [${level.toUpperCase()}] ${safeMsg}`;
    this.breadcrumbs.push(line);
    if (this.breadcrumbs.length > this.maxBreadcrumbs) {
      this.breadcrumbs.splice(0, this.breadcrumbs.length - this.maxBreadcrumbs);
    }
    try {
      this.rotateIfNeeded();
      appendFileSync(this.logFilePath, line + '\n', 'utf8');
    } catch {
      // Never crash app due to log write failures.
    }
  }

  readTail(maxLines = 30): string[] {
    try {
      if (existsSync(this.logFilePath)) {
        const text = readFileSync(this.logFilePath, 'utf8');
        const lines = text.split(/\r?\n/).filter((l) => l.length > 0);
        return lines.slice(-maxLines).map((l) => redactText(l));
      }
    } catch {
      // Fall back to in-memory breadcrumbs.
    }
    return this.breadcrumbs.slice(-maxLines);
  }

  getBreadcrumbs(): string[] {
    return [...this.breadcrumbs];
  }

  private rotateIfNeeded(): void {
    if (!existsSync(this.logFilePath)) return;
    const size = statSync(this.logFilePath).size;
    if (size < this.maxBytes) return;

    const oldest = `${this.logFilePath}.${this.maxBackups}`;
    if (existsSync(oldest)) {
      unlinkSync(oldest);
    }
    for (let i = this.maxBackups - 1; i >= 1; i--) {
      const src = `${this.logFilePath}.${i}`;
      const dst = `${this.logFilePath}.${i + 1}`;
      if (existsSync(src)) {
        renameSync(src, dst);
      }
    }
    renameSync(this.logFilePath, `${this.logFilePath}.1`);
  }
}
