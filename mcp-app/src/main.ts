import {
  App,
  applyDocumentTheme,
  applyHostStyleVariables,
} from '@modelcontextprotocol/ext-apps';
import { z } from 'zod/v4';

type AnyRecord = Record<string, any>;

interface AppState {
  toolName: string | null;
  toolArgs: AnyRecord | null;
  structured: AnyRecord | null;
  fallbackText: string | null;
  isError: boolean;
  running: boolean;
  runningStartedAt: number;
  runningJobs: AnyRecord[];
  runningLogLines: string[];
  activeTab: string;
  diagTab: string;
  jobsCache: AnyRecord[] | null;
  jobsLoading: boolean;
  openLogJobId: string | null;
  logData: AnyRecord | null;
  logGrep: string;
  toast: string | null;
  autoRefresh: boolean;
  busyAction: boolean;
}

const state: AppState = {
  toolName: null,
  toolArgs: null,
  structured: null,
  fallbackText: null,
  isError: false,
  running: false,
  runningStartedAt: Date.now(),
  runningJobs: [],
  runningLogLines: [],
  activeTab: 'lanes',
  diagTab: 'errors',
  jobsCache: null,
  jobsLoading: false,
  openLogJobId: null,
  logData: null,
  logGrep: '',
  toast: null,
  autoRefresh: false,
  busyAction: false,
};

const app = new App({ name: 'XCLane', version: '0.7.0' });
const ToggleAuxPaneSchema = z.object({ isError: z.boolean().optional() }).passthrough();

let runningPollTimer: number | null = null;
let autoRefreshTimer: number | null = null;
let toastTimer: number | null = null;

function el<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  className?: string,
  text?: string,
): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function showToast(msg: string) {
  state.toast = msg;
  render();
  if (toastTimer !== null) window.clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => {
    state.toast = null;
    render();
  }, 3000);
}

function fmtSec(val: unknown): string {
  const num = typeof val === 'number' ? val : Number(val);
  if (!Number.isFinite(num)) return '—';
  return `${num.toFixed(1)}s`;
}

function fmtBytes(bytes: unknown): string {
  const b = typeof bytes === 'number' ? bytes : Number(bytes);
  if (!Number.isFinite(b) || b < 0) return '—';
  if (b < 1024) return `${b} B`;
  const units = ['KB', 'MB', 'GB', 'TB'];
  let val = b / 1024;
  let idx = 0;
  while (val >= 1024 && idx < units.length - 1) {
    val /= 1024;
    idx++;
  }
  return `${val.toFixed(val >= 10 ? 1 : 2)} ${units[idx]}`;
}

function shortHash(hash: unknown): string {
  if (typeof hash !== 'string' || !hash) return '—';
  return hash.slice(0, 8);
}

function baseName(pathStr: unknown): string {
  if (typeof pathStr !== 'string' || !pathStr) return '—';
  const parts = pathStr.split('/').filter(Boolean);
  return parts[parts.length - 1] ?? pathStr;
}

function canCallTools(): boolean {
  return Boolean(app.getHostCapabilities()?.serverTools);
}

function canSendMessage(): boolean {
  return Boolean(app.getHostCapabilities()?.message);
}

async function openFileInHost(filePath: string, line?: number) {
  const cleanPath = filePath.trim();
  if (!cleanPath) return;
  if (cleanPath.startsWith('/')) {
    const uri = `file://${encodeURI(cleanPath)}`;
    try {
      const res = await app.request(
        {
          method: 'com.google.antigravity/toggle-aux-pane',
          params: { tabType: 'fileView', uri },
        } as unknown as Parameters<typeof app.request>[0],
        ToggleAuxPaneSchema,
      );
      if (!res?.isError) {
        return;
      }
    } catch {
      // Host may not support toggle-aux-pane (-32601) or has no aux pane (global view).
    }
  }
  const label = line ? `${cleanPath}:${line}` : cleanPath;
  try {
    await navigator.clipboard.writeText(label);
    showToast(`Copied ${baseName(cleanPath)}${line ? `:${line}` : ''}`);
  } catch {
    showToast(label);
  }
}

async function askAgent(promptText: string) {
  if (!canSendMessage()) return;
  try {
    await app.sendMessage({
      role: 'user',
      content: [{ type: 'text', text: promptText }],
    });
    showToast('Sent request to conversation');
  } catch (err) {
    showToast(`Failed to send message: ${String(err)}`);
  }
}

async function callTool(name: string, args: AnyRecord): Promise<AnyRecord | null> {
  if (!canCallTools()) return null;
  state.busyAction = true;
  render();
  try {
    const res = await app.callServerTool({ name, arguments: args });
    return res as AnyRecord;
  } catch (err) {
    showToast(`Tool ${name} failed: ${String(err)}`);
    return null;
  } finally {
    state.busyAction = false;
    render();
  }
}

function applyToolResult(result: AnyRecord) {
  stopRunningPoll();
  state.running = false;
  state.isError = Boolean(result?.isError);

  const sc = result?.structuredContent;
  if (sc && typeof sc === 'object') {
    state.structured = sc as AnyRecord;
    if (typeof sc.tool === 'string' && sc.tool) {
      state.toolName = sc.tool;
    }
    state.fallbackText = null;
  } else {
    state.structured = null;
    const content = Array.isArray(result?.content) ? result.content : [];
    const firstText = content.find((c: AnyRecord) => c?.type === 'text')?.text;
    if (typeof firstText === 'string') {
      try {
        const parsed = JSON.parse(firstText);
        if (parsed && typeof parsed === 'object') {
          state.structured = parsed;
        } else {
          state.fallbackText = firstText;
        }
      } catch {
        state.fallbackText = firstText;
      }
    }
  }

  if (state.toolName === 'xclane_status' && state.activeTab === 'jobs') {
    void refreshJobsList();
  }
  render();
}

function stopRunningPoll() {
  if (runningPollTimer !== null) {
    window.clearInterval(runningPollTimer);
    runningPollTimer = null;
  }
}

function startRunningPoll() {
  stopRunningPoll();
  if (!canCallTools()) return;
  const poll = async () => {
    if (!state.running) return;
    try {
      const res = await app.callServerTool({
        name: 'xclane_job',
        arguments: { action: 'list', limit: 10 },
      });
      const sc = (res as AnyRecord)?.structuredContent;
      const entries = Array.isArray(sc?.data) ? sc.data : [];
      state.runningJobs = entries.filter((j: AnyRecord) => j.state === 'running');
      const active = state.runningJobs[0];
      if (active?.jobId && active?.logPath) {
        const logRes = await app.callServerTool({
          name: 'xclane_job',
          arguments: { action: 'log', jobId: active.jobId, tailLines: 25 },
        });
        const logSc = (logRes as AnyRecord)?.structuredContent;
        if (Array.isArray(logSc?.data?.lines)) {
          state.runningLogLines = logSc.data.lines;
        }
      }
      render();
    } catch {
      // Ignore transient poll errors while tool is active
    }
  };
  void poll();
  runningPollTimer = window.setInterval(() => {
    void poll();
  }, 2000);
}

function toggleAutoRefresh() {
  state.autoRefresh = !state.autoRefresh;
  if (autoRefreshTimer !== null) {
    window.clearInterval(autoRefreshTimer);
    autoRefreshTimer = null;
  }
  if (state.autoRefresh && state.toolName === 'xclane_status' && canCallTools()) {
    autoRefreshTimer = window.setInterval(() => {
      void refreshStatus(false);
    }, 3000);
  }
  render();
}

async function refreshStatus(includeSizes: boolean) {
  const args: AnyRecord = {};
  if (typeof state.toolArgs?.cwd === 'string' && state.toolArgs.cwd) {
    args.cwd = state.toolArgs.cwd;
  } else if (typeof state.structured?.data?.repoWorktree === 'string') {
    args.cwd = state.structured.data.repoWorktree;
  }
  if (includeSizes || state.structured?.data?.storage) {
    args.sizes = true;
  }
  const res = await callTool('xclane_status', args);
  if (res) {
    applyToolResult(res);
    if (state.activeTab === 'jobs') {
      await refreshJobsList();
    }
  }
}

async function refreshJobsList() {
  if (!canCallTools()) return;
  state.jobsLoading = true;
  render();
  try {
    const res = await app.callServerTool({
      name: 'xclane_job',
      arguments: { action: 'list', limit: 20 },
    });
    const sc = (res as AnyRecord)?.structuredContent;
    state.jobsCache = Array.isArray(sc?.data) ? sc.data : [];
  } catch (err) {
    showToast(`Failed to load jobs: ${String(err)}`);
  } finally {
    state.jobsLoading = false;
    render();
  }
}

async function loadJobLog(jobId: string) {
  if (!canCallTools()) return;
  state.openLogJobId = jobId;
  const args: AnyRecord = { action: 'log', jobId, tailLines: 150 };
  if (state.logGrep.trim()) args.grep = state.logGrep.trim();
  const res = await callTool('xclane_job', args);
  if (res?.structuredContent?.data) {
    state.logData = res.structuredContent.data;
    render();
  }
}

function makeBadge(label: string, tone: 'neutral' | 'success' | 'danger' | 'warning' | 'info' = 'neutral'): HTMLElement {
  const cls = tone === 'neutral' ? 'badge' : `badge badge-${tone}`;
  return el('span', cls, label);
}

function jobStateTone(jobState: string): 'success' | 'danger' | 'info' {
  if (jobState === 'completed') return 'success';
  if (jobState === 'failed' || jobState === 'cancelled') return 'danger';
  return 'info';
}

function renderJobsTable(jobs: AnyRecord[], withActions: boolean): HTMLElement {
  const wrap = el('div', 'table-wrap');
  const tbl = el('table');
  const thead = el('thead');
  const hr = el('tr');
  const cols = withActions
    ? ['Job', 'Tool', 'State', 'Elapsed', 'Last Status', 'Actions']
    : ['Job', 'Tool', 'State', 'Elapsed', 'Last Status'];
  for (const h of cols) hr.appendChild(el('th', undefined, h));
  thead.appendChild(hr);
  tbl.appendChild(thead);

  const tbody = el('tbody');
  for (const j of jobs) {
    const tr = el('tr');
    tr.appendChild(el('td', 'mono', String(j.jobId)));
    tr.appendChild(el('td', 'mono', String(j.tool)));
    const stTd = el('td');
    stTd.appendChild(makeBadge(String(j.state), jobStateTone(String(j.state))));
    tr.appendChild(stTd);
    tr.appendChild(el('td', undefined, fmtSec(j.elapsedSeconds)));
    tr.appendChild(el('td', undefined, String(j.lastStatus ?? '—')));
    if (withActions) {
      const actTd = el('td');
      const btnGroup = el('div', 'actions');
      if (j.logPath && canCallTools()) {
        btnGroup.appendChild(
          makeButton('Log', () => {
            void loadJobLog(String(j.jobId));
          }, { small: true }),
        );
      }
      if (j.state === 'running' && canCallTools()) {
        btnGroup.appendChild(
          makeButton('Cancel', async () => {
            await callTool('xclane_job', { action: 'cancel', jobId: j.jobId });
            await refreshJobsList();
          }, { variant: 'danger', small: true }),
        );
      }
      actTd.appendChild(btnGroup);
      tr.appendChild(actTd);
    }
    tbody.appendChild(tr);
  }
  tbl.appendChild(tbody);
  wrap.appendChild(tbl);
  return wrap;
}

function makeButton(
  label: string,
  onClick: () => void,
  opts: { variant?: 'default' | 'primary' | 'danger'; small?: boolean; disabled?: boolean } = {},
): HTMLButtonElement {
  const parts = ['btn'];
  if (opts.variant === 'primary') parts.push('btn-primary');
  if (opts.variant === 'danger') parts.push('btn-danger');
  if (opts.small) parts.push('btn-sm');
  const btn = el('button', parts.join(' '), label);
  btn.type = 'button';
  btn.disabled = Boolean(opts.disabled);
  btn.addEventListener('click', onClick);
  return btn;
}

function makePill(label: string, value: string): HTMLElement {
  const p = el('span', 'pill');
  p.appendChild(el('span', undefined, `${label}:`));
  p.appendChild(el('strong', 'mono', value));
  return p;
}

function makeKPI(label: string, value: string, sub?: string): HTMLElement {
  const box = el('div', 'kpi');
  box.appendChild(el('div', 'kpi-label', label));
  box.appendChild(el('div', 'kpi-value', value));
  if (sub) box.appendChild(el('div', 'kpi-sub', sub));
  return box;
}

function renderRunningView(root: HTMLElement) {
  const card = el('div', 'card');
  const header = el('div', 'header');
  const left = el('div', 'header-left');
  left.appendChild(el('span', 'spinner'));
  const titleWrap = el('div', 'header-title-wrap');
  const toolLabel = state.toolName ?? 'xclane';
  titleWrap.appendChild(el('h2', 'title', `Running ${toolLabel}…`));
  const scheme = state.toolArgs?.scheme ? `Scheme: ${state.toolArgs.scheme}` : '';
  const cwd = state.toolArgs?.cwd ? baseName(state.toolArgs.cwd) : '';
  const subParts = [scheme, cwd].filter(Boolean);
  if (subParts.length > 0) {
    titleWrap.appendChild(el('div', 'subtitle', subParts.join(' · ')));
  }
  left.appendChild(titleWrap);
  header.appendChild(left);

  const actions = el('div', 'actions');
  const elapsed = Math.max(0, (Date.now() - state.runningStartedAt) / 1000);
  actions.appendChild(makeBadge(`${elapsed.toFixed(0)}s`, 'info'));
  const activeJob = state.runningJobs[0];
  if (activeJob?.jobId && canCallTools()) {
    actions.appendChild(
      makeButton('Cancel', async () => {
        await callTool('xclane_job', { action: 'cancel', jobId: activeJob.jobId });
      }, { variant: 'danger', small: true, disabled: state.busyAction }),
    );
  }
  header.appendChild(actions);
  card.appendChild(header);

  if (activeJob?.lastStatus) {
    const pills = el('div', 'pills');
    pills.appendChild(makePill('Job', String(activeJob.jobId)));
    pills.appendChild(makePill('Status', String(activeJob.lastStatus)));
    card.appendChild(pills);
  }

  if (state.runningLogLines.length > 0) {
    card.appendChild(el('pre', 'log-box', state.runningLogLines.join('\n')));
  } else {
    card.appendChild(el('div', 'muted', 'Waiting for xcodebuild progress updates…'));
  }

  root.appendChild(card);
}

function renderTimingsBar(timings: AnyRecord): HTMLElement | null {
  const phases: Array<[string, string, string]> = [
    ['setupSeconds', 'Setup', '#64748b'],
    ['acquireSeconds', 'Acquire', '#0ea5e9'],
    ['checkoutSeconds', 'Checkout', '#06b6d4'],
    ['syncSeconds', 'Sync', '#8b5cf6'],
    ['prepareSeconds', 'Prepare', '#a855f7'],
    ['bootstrapSeconds', 'Bootstrap', '#ec4899'],
    ['commandSeconds', 'Build/Test', '#3b82f6'],
    ['writeBackSeconds', 'Write-back', '#10b981'],
    ['finalizeSeconds', 'Finalize', '#14b8a6'],
    ['handoutSeconds', 'Handout', '#f59e0b'],
  ];
  const active = phases
    .map(([key, label, color]) => ({ label, color, val: Number(timings[key] ?? 0) }))
    .filter((p) => Number.isFinite(p.val) && p.val > 0.01);
  const total = active.reduce((acc, p) => acc + p.val, 0);
  if (total <= 0) return null;

  const wrap = el('div', 'list');
  const bar = el('div', 'timings-bar');
  for (const p of active) {
    const seg = el('div', 'timing-seg');
    seg.style.width = `${Math.max(1.5, (p.val / total) * 100)}%`;
    seg.style.background = p.color;
    seg.title = `${p.label}: ${p.val.toFixed(2)}s`;
    bar.appendChild(seg);
  }
  wrap.appendChild(bar);

  const legend = el('div', 'timing-legend');
  for (const p of active) {
    const item = el('span');
    const dot = el('span', 'timing-dot');
    dot.style.background = p.color;
    item.appendChild(dot);
    item.appendChild(document.createTextNode(`${p.label} ${p.val.toFixed(1)}s`));
    legend.appendChild(item);
  }
  wrap.appendChild(legend);
  return wrap;
}

function renderDiagnosticRow(diag: AnyRecord, kind: 'error' | 'warning'): HTMLElement {
  const row = el('div', `diag-item diag-${kind}`);
  if (diag.file) {
    const loc = el('div', 'diag-loc');
    const locStr = [
      diag.file,
      diag.line !== undefined && diag.line !== null ? String(diag.line) : null,
      diag.column !== undefined && diag.column !== null ? String(diag.column) : null,
    ]
      .filter(Boolean)
      .join(':');
    const linkBtn = el('button', 'file-link', locStr);
    linkBtn.type = 'button';
    linkBtn.title = 'Open file in side pane or copy path';
    linkBtn.addEventListener('click', () => {
      void openFileInHost(String(diag.file), typeof diag.line === 'number' ? diag.line : undefined);
    });
    loc.appendChild(linkBtn);
    row.appendChild(loc);
  }
  row.appendChild(el('div', 'diag-msg', String(diag.message ?? '')));
  return row;
}

function renderBuildSummaryCard(summaryText: string, data: AnyRecord): HTMLElement {
  const card = el('div', 'card');
  const ok = Boolean(data.ok);

  const header = el('div', 'header');
  const left = el('div', 'header-left');
  left.appendChild(makeBadge(ok ? 'PASSED' : 'FAILED', ok ? 'success' : 'danger'));
  const tw = el('div', 'header-title-wrap');
  tw.appendChild(el('h2', 'title', summaryText || (ok ? 'Build succeeded' : 'Build failed')));
  if (data.logPath) {
    tw.appendChild(el('div', 'subtitle mono', String(data.logPath)));
  }
  left.appendChild(tw);
  header.appendChild(left);

  const actions = el('div', 'actions');
  if (data.logPath) {
    actions.appendChild(
      makeButton('Open Log Path', () => {
        void openFileInHost(String(data.logPath));
      }, { small: true }),
    );
  }
  if (!ok && canSendMessage()) {
    actions.appendChild(
      makeButton('Ask Agent to Fix', () => {
        const errs = Array.isArray(data.errors) ? data.errors.slice(0, 5) : [];
        const errSnippet = errs
          .map((e: AnyRecord) => `${e.file ?? ''}${e.line ? `:${e.line}` : ''}: ${e.message ?? ''}`)
          .join('\n');
        const failTests = Array.isArray(data.tests?.failures) ? data.tests.failures.slice(0, 5) : [];
        const testSnippet = failTests
          .map((f: AnyRecord) => `${f.testName}: ${f.message}`)
          .join('\n');
        const details = [errSnippet, testSnippet].filter(Boolean).join('\n');
        void askAgent(`Please investigate and fix the failing ${state.toolName ?? 'xclane'} run on lane ${data.lane}:\n${details}`);
      }, { variant: 'primary', small: true }),
    );
  }
  header.appendChild(actions);
  card.appendChild(header);

  const pills = el('div', 'pills');
  if (data.lane !== undefined) pills.appendChild(makePill('Lane', String(data.lane)));
  if (data.durationSeconds !== undefined) pills.appendChild(makePill('Duration', fmtSec(data.durationSeconds)));
  if (data.exitCode !== undefined) pills.appendChild(makePill('Exit', String(data.exitCode)));
  if (data.simulator) pills.appendChild(makePill('Simulator', String(data.simulator)));
  if (typeof data.compiledSwiftFiles === 'number' && data.compiledSwiftFiles > 0) {
    pills.appendChild(makePill('Swift Files', String(data.compiledSwiftFiles)));
  }
  if (typeof data.syncedFiles === 'number' && data.syncedFiles > 0) {
    pills.appendChild(makePill('Synced', String(data.syncedFiles)));
  }
  if (Array.isArray(data.affectedTargets) && data.affectedTargets.length > 0) {
    pills.appendChild(makePill('Affected', data.affectedTargets.join(', ')));
  }
  card.appendChild(pills);

  if (data.timings && typeof data.timings === 'object') {
    const bar = renderTimingsBar(data.timings);
    if (bar) card.appendChild(bar);
  }

  if (data.tests && typeof data.tests === 'object') {
    const tests = data.tests;
    const grid = el('div', 'kpi-grid');
    grid.appendChild(makeKPI('Passed', String(tests.passed ?? 0)));
    grid.appendChild(makeKPI('Failed', String(tests.failed ?? 0)));
    grid.appendChild(makeKPI('Skipped', String(tests.skipped ?? 0)));
    card.appendChild(grid);

    if (Array.isArray(tests.failures) && tests.failures.length > 0) {
      const list = el('div', 'list');
      for (const f of tests.failures) {
        list.appendChild(
          renderDiagnosticRow(
            {
              file: f.file,
              line: f.line,
              message: `${f.testName}: ${f.message}`,
            },
            'error',
          ),
        );
      }
      card.appendChild(list);
    }
  }

  if (Array.isArray(data.shards) && data.shards.length > 0) {
    const shardPills = el('div', 'pills');
    for (const sh of data.shards) {
      const tone = sh.failed === 0 && sh.exitCode === 0 ? 'success' : 'danger';
      const label = `Shard ${sh.shard} (${sh.simulatorName ?? sh.simulator}): ${sh.passed}✓ ${sh.failed}✗ (${fmtSec(sh.durationSeconds)})`;
      shardPills.appendChild(makeBadge(label, tone));
    }
    card.appendChild(shardPills);
  }

  const errors = Array.isArray(data.errors) ? data.errors : [];
  const warnings = Array.isArray(data.warnings) ? data.warnings : [];
  const warningCount = Math.max(Number(data.warningCount ?? 0), warnings.length);
  const failureTail = Array.isArray(data.failureTail) ? data.failureTail : [];

  if (errors.length > 0 || warningCount > 0 || failureTail.length > 0) {
    const availTabs: Array<{ id: string; label: string }> = [];
    if (errors.length > 0) availTabs.push({ id: 'errors', label: `Errors (${errors.length})` });
    if (warningCount > 0) availTabs.push({ id: 'warnings', label: `Warnings (${warningCount})` });
    if (failureTail.length > 0) availTabs.push({ id: 'tail', label: 'Failure Tail' });

    if (!availTabs.some((t) => t.id === state.diagTab)) {
      state.diagTab = availTabs[0].id;
    }

    const tabs = el('div', 'tabs');
    for (const t of availTabs) {
      const btn = el('button', `tab ${state.diagTab === t.id ? 'active' : ''}`, t.label);
      btn.type = 'button';
      btn.addEventListener('click', () => {
        state.diagTab = t.id;
        render();
      });
      tabs.appendChild(btn);
    }
    card.appendChild(tabs);

    if (state.diagTab === 'errors') {
      const list = el('div', 'list');
      for (const err of errors) list.appendChild(renderDiagnosticRow(err, 'error'));
      card.appendChild(list);
    } else if (state.diagTab === 'warnings') {
      const list = el('div', 'list');
      for (const w of warnings) list.appendChild(renderDiagnosticRow(w, 'warning'));
      if (data.warningsNote) {
        list.appendChild(el('div', 'muted', String(data.warningsNote)));
      }
      card.appendChild(list);
    } else if (state.diagTab === 'tail') {
      card.appendChild(el('pre', 'log-box', failureTail.join('\n')));
    }
  }

  return card;
}

function renderStatusDashboard(root: HTMLElement, data: AnyRecord) {
  const card = el('div', 'card');
  const header = el('div', 'header');
  const left = el('div', 'header-left');
  left.appendChild(makeBadge('XCLANE', 'info'));
  const tw = el('div', 'header-title-wrap');
  tw.appendChild(el('h2', 'title', 'Build Lanes & Simulator Coordinator'));
  tw.appendChild(
    el(
      'div',
      'subtitle mono',
      data.repoWorktree ? `Worktree: ${data.repoWorktree}` : `Root: ${data.root ?? '—'}`,
    ),
  );
  left.appendChild(tw);
  header.appendChild(left);

  const actions = el('div', 'actions');
  if (canCallTools()) {
    actions.appendChild(
      makeButton('Refresh', () => {
        void refreshStatus(false);
      }, { small: true, disabled: state.busyAction }),
    );
    actions.appendChild(
      makeButton(state.autoRefresh ? 'Auto: ON' : 'Auto: OFF', toggleAutoRefresh, {
        variant: state.autoRefresh ? 'primary' : 'default',
        small: true,
      }),
    );
    actions.appendChild(
      makeButton('Prune Cache', async () => {
        const res = await callTool('xclane_lanes', { action: 'prune', cwd: data.repoWorktree });
        if (res?.structuredContent?.summary) {
          showToast(String(res.structuredContent.summary));
          await refreshStatus(false);
        }
      }, { small: true, disabled: state.busyAction }),
    );
  }
  header.appendChild(actions);
  card.appendChild(header);

  const permits = Array.isArray(data.activePermits) ? data.activePermits : [];
  const gui = data.gui ?? {};
  const lanes = Array.isArray(data.lanes) ? data.lanes : [];
  const sims = Array.isArray(data.simulators) ? data.simulators : [];
  const busySims = sims.filter((s: AnyRecord) => s.busy).length;

  const kpis = el('div', 'kpi-grid');
  kpis.appendChild(
    makeKPI(
      'Permits',
      `${permits.length} / ${data.maxConcurrent ?? '?'}`,
      permits.length > 0 ? permits.map((p: AnyRecord) => `pid ${p.owner?.pid}`).join(', ') : 'Idle',
    ),
  );
  kpis.appendChild(
    makeKPI(
      'Xcode GUI',
      gui.busy ? 'Busy' : 'Idle',
      Array.isArray(gui.reasons) && gui.reasons.length > 0 ? gui.reasons.join(', ') : 'Ready for agent builds',
    ),
  );
  kpis.appendChild(
    makeKPI(
      'Build Lanes',
      `${lanes.length} / ${data.configuredLanes ?? lanes.length}`,
      lanes.filter((l: AnyRecord) => l.status === 'warm').length + ' warm',
    ),
  );
  kpis.appendChild(
    makeKPI(
      'Simulators',
      String(sims.length),
      `${busySims} busy · ${sims.length - busySims} idle`,
    ),
  );
  card.appendChild(kpis);

  if (Array.isArray(data.warnings) && data.warnings.length > 0) {
    for (const w of data.warnings) {
      const warnBox = el('div', 'alert warning');
      warnBox.textContent = `⚠ ${String(w)}`;
      card.appendChild(warnBox);
    }
  }

  const tabDefs = [
    { id: 'lanes', label: `Lanes (${lanes.length})` },
    { id: 'jobs', label: `Jobs${state.jobsCache ? ` (${state.jobsCache.length})` : ''}` },
    { id: 'simulators', label: `Simulators (${sims.length})` },
    { id: 'storage', label: 'Storage' },
  ];
  const tabs = el('div', 'tabs');
  for (const t of tabDefs) {
    const btn = el('button', `tab ${state.activeTab === t.id ? 'active' : ''}`, t.label);
    btn.type = 'button';
    btn.addEventListener('click', () => {
      state.activeTab = t.id;
      if (t.id === 'jobs' && state.jobsCache === null && canCallTools()) {
        void refreshJobsList();
      }
      render();
    });
    tabs.appendChild(btn);
  }
  card.appendChild(tabs);

  if (state.activeTab === 'lanes') {
    if (lanes.length === 0) {
      const msg = data.repoWorktree
        ? 'No lanes provisioned yet for this repository.'
        : 'Pass a git repository cwd to inspect repo-specific lanes.';
      card.appendChild(el('div', 'muted', msg));
    } else {
      const wrap = el('div', 'table-wrap');
      const tbl = el('table');
      const thead = el('thead');
      const hr = el('tr');
      for (const h of ['Lane', 'Status', 'Source', 'HEAD', 'Dirty', 'Last Build', 'Size']) {
        hr.appendChild(el('th', undefined, h));
      }
      thead.appendChild(hr);
      tbl.appendChild(thead);

      const tbody = el('tbody');
      for (const lane of lanes) {
        const tr = el('tr');
        tr.appendChild(el('td', 'mono', `#${lane.lane}`));
        const stCell = el('td');
        const stTone = lane.busy ? 'warning' : lane.status === 'warm' ? 'success' : 'neutral';
        stCell.appendChild(makeBadge(String(lane.status ?? 'unknown'), stTone));
        tr.appendChild(stCell);
        tr.appendChild(el('td', 'mono', baseName(lane.source)));
        tr.appendChild(el('td', 'mono', shortHash(lane.head)));
        tr.appendChild(el('td', undefined, String(lane.dirtyCount ?? 0)));
        tr.appendChild(el('td', undefined, lane.lastCommandSeconds != null ? fmtSec(lane.lastCommandSeconds) : '—'));
        tr.appendChild(el('td', undefined, lane.sizeBytes != null ? fmtBytes(lane.sizeBytes) : '—'));
        tbody.appendChild(tr);
      }
      tbl.appendChild(tbody);
      wrap.appendChild(tbl);
      card.appendChild(wrap);
    }
  } else if (state.activeTab === 'jobs') {
    const toolbar = el('div', 'toolbar');
    toolbar.appendChild(el('span', 'muted', 'Active and recent MCP background jobs'));
    if (canCallTools()) {
      toolbar.appendChild(
        makeButton(state.jobsLoading ? 'Loading…' : 'Reload Jobs', () => {
          void refreshJobsList();
        }, { small: true, disabled: state.jobsLoading }),
      );
    }
    card.appendChild(toolbar);

    const jobs = state.jobsCache ?? [];
    if (jobs.length === 0) {
      card.appendChild(el('div', 'muted', state.jobsLoading ? 'Fetching jobs…' : 'No background jobs recorded in this MCP session.'));
    } else {
      card.appendChild(renderJobsTable(jobs, true));
    }

    if (state.openLogJobId && state.logData) {
      const logToolbar = el('div', 'toolbar');
      logToolbar.appendChild(el('span', 'mono', `Log: ${state.openLogJobId} (${state.logData.returnedLines}/${state.logData.totalLines} lines)`));
      const filterRow = el('div', 'actions');
      const input = el('input', 'input') as HTMLInputElement;
      input.placeholder = 'Filter log (grep)…';
      input.value = state.logGrep;
      input.addEventListener('input', () => {
        state.logGrep = input.value;
      });
      filterRow.appendChild(input);
      filterRow.appendChild(
        makeButton('Filter', () => {
          if (state.openLogJobId) void loadJobLog(state.openLogJobId);
        }, { small: true }),
      );
      filterRow.appendChild(
        makeButton('Close', () => {
          state.openLogJobId = null;
          state.logData = null;
          render();
        }, { small: true }),
      );
      logToolbar.appendChild(filterRow);
      card.appendChild(logToolbar);
      const lines = Array.isArray(state.logData.lines) ? state.logData.lines : [];
      card.appendChild(el('pre', 'log-box', lines.join('\n') || '(no matching lines)'));
    }
  } else if (state.activeTab === 'simulators') {
    if (canCallTools()) {
      const simBar = el('div', 'toolbar');
      simBar.appendChild(el('span', 'muted', 'Isolated xclane simulator clones'));
      const simBtns = el('div', 'actions');
      simBtns.appendChild(
        makeButton('Slim All', async () => {
          const res = await callTool('xclane_sim', { action: 'slim' });
          if (res?.structuredContent?.summary) showToast(String(res.structuredContent.summary));
        }, { small: true, disabled: state.busyAction }),
      );
      simBtns.appendChild(
        makeButton('Prune Idle', async () => {
          const res = await callTool('xclane_sim', { action: 'prune' });
          if (res?.structuredContent?.summary) {
            showToast(String(res.structuredContent.summary));
            await refreshStatus(false);
          }
        }, { small: true, disabled: state.busyAction }),
      );
      simBar.appendChild(simBtns);
      card.appendChild(simBar);
    }

    if (sims.length === 0) {
      card.appendChild(el('div', 'muted', 'No managed simulator clones created yet.'));
    } else {
      const wrap = el('div', 'table-wrap');
      const tbl = el('table');
      const thead = el('thead');
      const hr = el('tr');
      for (const h of ['Name', 'State', 'Baseline', 'UDID']) {
        hr.appendChild(el('th', undefined, h));
      }
      thead.appendChild(hr);
      tbl.appendChild(thead);
      const tbody = el('tbody');
      for (const s of sims) {
        const tr = el('tr');
        tr.appendChild(el('td', undefined, String(s.name)));
        const stTd = el('td');
        stTd.appendChild(makeBadge(s.busy ? 'busy' : 'idle', s.busy ? 'warning' : 'success'));
        tr.appendChild(stTd);
        tr.appendChild(el('td', undefined, String(s.baselineName ?? '—')));
        tr.appendChild(el('td', 'mono', String(s.udid)));
        tbody.appendChild(tr);
      }
      tbl.appendChild(tbody);
      wrap.appendChild(tbl);
      card.appendChild(wrap);
    }
  } else if (state.activeTab === 'storage') {
    const st = data.storage;
    if (!st) {
      const box = el('div', 'toolbar');
      box.appendChild(el('span', 'muted', 'Disk usage breakdown is computed on demand.'));
      if (canCallTools()) {
        box.appendChild(
          makeButton('Calculate Disk Sizes', () => {
            void refreshStatus(true);
          }, { variant: 'primary', small: true, disabled: state.busyAction }),
        );
      }
      card.appendChild(box);
    } else {
      const grid = el('div', 'kpi-grid');
      grid.appendChild(makeKPI(
        'Total',
        fmtBytes(st.totalPhysicalBytes),
        st.sharedCloneSavingsBytes > 0 ? `APFS clones save ${fmtBytes(st.sharedCloneSavingsBytes)}` : undefined,
      ));
      grid.appendChild(makeKPI('Lanes', fmtBytes(st.lanesPhysicalBytes)));
      grid.appendChild(makeKPI('Compilation Cache', fmtBytes(st.compilationCachePhysicalBytes)));
      if ((st.laneCompilationCachePhysicalBytes ?? 0) > 0) {
        grid.appendChild(makeKPI('Lane Xcode Cache', fmtBytes(st.laneCompilationCachePhysicalBytes)));
      }
      grid.appendChild(makeKPI('dSYM Cache', fmtBytes(st.dsymCachePhysicalBytes ?? 0)));
      grid.appendChild(makeKPI('Shared SDK Cache', fmtBytes(st.sharedSDKCachePhysicalBytes)));
      grid.appendChild(makeKPI('Simulators', fmtBytes(st.simulatorsPhysicalBytes)));
      grid.appendChild(makeKPI('Logs', fmtBytes(st.logsPhysicalBytes)));
      card.appendChild(grid);
    }
  }

  root.appendChild(card);
}

function renderJobCard(root: HTMLElement, summaryText: string, data: AnyRecord) {
  if (Array.isArray(data)) {
    const card = el('div', 'card');
    const hdr = el('div', 'header');
    const left = el('div', 'header-left');
    left.appendChild(makeBadge('JOBS', 'info'));
    left.appendChild(el('h2', 'title', summaryText || `${data.length} background job(s)`));
    hdr.appendChild(left);
    card.appendChild(hdr);
    if (data.length === 0) {
      card.appendChild(el('div', 'muted', 'No background jobs recorded.'));
    } else {
      card.appendChild(renderJobsTable(data, false));
    }
    root.appendChild(card);
    return;
  }

  if (Array.isArray(data?.lines)) {
    const card = el('div', 'card');
    const hdr = el('div', 'header');
    const left = el('div', 'header-left');
    left.appendChild(makeBadge('LOG', 'info'));
    const tw = el('div', 'header-title-wrap');
    tw.appendChild(el('h2', 'title', `Job ${data.jobId} Log`));
    tw.appendChild(el('div', 'subtitle mono', `${data.returnedLines} / ${data.totalLines} lines · ${data.logPath}`));
    left.appendChild(tw);
    hdr.appendChild(left);
    card.appendChild(hdr);
    card.appendChild(el('pre', 'log-box', data.lines.join('\n') || '(empty log)'));
    root.appendChild(card);
    return;
  }

  const card = el('div', 'card');
  const jobState = String(data.state ?? 'unknown');
  const tone = jobStateTone(jobState);
  const hdr = el('div', 'header');
  const left = el('div', 'header-left');
  left.appendChild(makeBadge(jobState.toUpperCase(), tone));
  const tw = el('div', 'header-title-wrap');
  tw.appendChild(el('h2', 'title', summaryText || `Job ${data.jobId}`));
  tw.appendChild(el('div', 'subtitle mono', `${data.tool ?? ''} · ${data.cwd ?? ''}`));
  left.appendChild(tw);
  hdr.appendChild(left);

  if (canCallTools()) {
    const actions = el('div', 'actions');
    actions.appendChild(
      makeButton('Refresh', async () => {
        const res = await callTool('xclane_job', { action: 'status', jobId: data.jobId });
        if (res) applyToolResult(res);
      }, { small: true, disabled: state.busyAction }),
    );
    if (data.logPath) {
      actions.appendChild(
        makeButton('View Log', () => {
          void loadJobLog(String(data.jobId));
        }, { small: true, disabled: state.busyAction }),
      );
    }
    if (jobState === 'running') {
      actions.appendChild(
        makeButton('Cancel', async () => {
          const res = await callTool('xclane_job', { action: 'cancel', jobId: data.jobId });
          if (res) applyToolResult(res);
        }, { variant: 'danger', small: true, disabled: state.busyAction }),
      );
    }
    hdr.appendChild(actions);
  }
  card.appendChild(hdr);

  const pills = el('div', 'pills');
  pills.appendChild(makePill('Job', String(data.jobId)));
  pills.appendChild(makePill('Elapsed', fmtSec(data.elapsedSeconds)));
  if (data.logPath) pills.appendChild(makePill('Log', baseName(data.logPath)));
  card.appendChild(pills);

  if (Array.isArray(data.recentStatus) && data.recentStatus.length > 0) {
    const list = el('div', 'list');
    for (const s of data.recentStatus.slice(-8)) {
      list.appendChild(el('div', 'muted mono', `• ${s}`));
    }
    card.appendChild(list);
  }

  if (state.openLogJobId === data.jobId && state.logData) {
    const lines = Array.isArray(state.logData.lines) ? state.logData.lines : [];
    card.appendChild(el('pre', 'log-box', lines.join('\n') || '(empty log)'));
  }

  root.appendChild(card);

  if (data.structuredResult?.data && typeof data.structuredResult.data === 'object') {
    const inner = data.structuredResult;
    const innerTool = typeof inner.tool === 'string' ? inner.tool : data.tool;
    const innerData = inner.data as AnyRecord;
    const isBuildLike = (innerTool === 'xclane_build' || innerTool === 'xclane_test' || innerTool === 'xclane_run')
      || (typeof innerData.exitCode === 'number' && typeof innerData.lane === 'number');
    if (isBuildLike) {
      root.appendChild(
        renderBuildSummaryCard(
          String(inner.summary ?? ''),
          innerData,
        ),
      );
    } else {
      renderGenericDataCard(root, String(inner.summary ?? ''), innerData);
    }
  }
}

function renderDoctorCard(root: HTMLElement, data: AnyRecord) {
  const card = el('div', 'card');
  const ok = Boolean(data.ok);
  const hdr = el('div', 'header');
  const left = el('div', 'header-left');
  left.appendChild(makeBadge(ok ? 'HEALTHY' : 'ISSUES', ok ? 'success' : 'warning'));
  const tw = el('div', 'header-title-wrap');
  tw.appendChild(el('h2', 'title', 'XCLane Doctor Diagnostics'));
  tw.appendChild(el('div', 'subtitle mono', String(data.configPath ?? data.root ?? '')));
  left.appendChild(tw);
  hdr.appendChild(left);
  card.appendChild(hdr);

  const checks = Array.isArray(data.checks) ? data.checks : [];
  if (checks.length > 0) {
    const wrap = el('div', 'table-wrap');
    const tbl = el('table');
    const tbody = el('tbody');
    for (const c of checks) {
      const tr = el('tr');
      const stTd = el('td');
      stTd.appendChild(makeBadge(c.ok ? 'OK' : 'FAIL', c.ok ? 'success' : 'danger'));
      tr.appendChild(stTd);
      tr.appendChild(el('td', 'mono', String(c.name)));
      tr.appendChild(el('td', undefined, String(c.detail)));
      tbody.appendChild(tr);
    }
    tbl.appendChild(tbody);
    wrap.appendChild(tbl);
    card.appendChild(wrap);
  }

  if (data.profile && typeof data.profile === 'object') {
    const p = data.profile;
    const grid = el('div', 'kpi-grid');
    grid.appendChild(makeKPI('Lane', `#${p.lane}`));
    grid.appendChild(makeKPI('build.db', fmtBytes(p.buildDbSizeBytes)));
    grid.appendChild(makeKPI('.xcbuilddata', `${p.xcbuilddataCount} files`, fmtBytes(p.xcbuilddataTotalBytes)));
    grid.appendChild(makeKPI('Reclaimable', fmtBytes(p.reclaimableXCBuildDataBytes)));
    card.appendChild(grid);

    if (Array.isArray(p.topSlowestTasks) && p.topSlowestTasks.length > 0) {
      const list = el('div', 'list');
      for (const t of p.topSlowestTasks.slice(0, 6)) {
        list.appendChild(el('div', 'muted mono', `${fmtSec(t.durationSeconds)} — ${t.task}`));
      }
      card.appendChild(list);
    }
  }

  root.appendChild(card);
}

function renderGenericDataCard(root: HTMLElement, summaryText: string, data: unknown) {
  const card = el('div', 'card');
  const hdr = el('div', 'header');
  const left = el('div', 'header-left');
  left.appendChild(makeBadge(state.toolName ?? 'xclane', 'info'));
  left.appendChild(el('h2', 'title', summaryText || 'Result'));
  hdr.appendChild(left);
  card.appendChild(hdr);
  card.appendChild(el('pre', 'log-box', JSON.stringify(data, null, 2)));
  root.appendChild(card);
}

function renderErrorCard(root: HTMLElement, sc: AnyRecord | null) {
  const card = el('div', 'card');
  const err = sc?.error ?? {};
  const hdr = el('div', 'header');
  const left = el('div', 'header-left');
  left.appendChild(makeBadge(String(err.code ?? 'error'), 'danger'));
  if (err.retryable) left.appendChild(makeBadge('retryable', 'warning'));
  left.appendChild(el('h2', 'title', String(err.message ?? state.fallbackText ?? 'Tool call failed')));
  hdr.appendChild(left);
  if (canSendMessage()) {
    hdr.appendChild(
      makeButton('Ask Agent', () => {
        void askAgent(`XCLane returned error (${err.code ?? 'error'}): ${err.message ?? state.fallbackText ?? ''}`);
      }, { variant: 'primary', small: true }),
    );
  }
  card.appendChild(hdr);

  if (err.hint) {
    card.appendChild(el('div', 'muted', `Hint: ${err.hint}`));
  }
  if (Array.isArray(err.next) && err.next.length > 0) {
    const list = el('div', 'list');
    for (const act of err.next) {
      list.appendChild(el('div', 'mono', `${act.command} — ${act.why}`));
    }
    card.appendChild(list);
  }
  root.appendChild(card);
}

function render() {
  const root = document.getElementById('app');
  if (!root) return;
  root.replaceChildren();

  const shell = el('div', 'shell');
  if (state.toast) {
    shell.appendChild(el('div', 'toast', state.toast));
  }

  if (state.running) {
    renderRunningView(shell);
    root.appendChild(shell);
    return;
  }

  const sc = state.structured;
  if (!sc) {
    if (state.fallbackText) {
      const card = el('div', 'card');
      card.appendChild(el('pre', 'log-box', state.fallbackText));
      shell.appendChild(card);
    } else {
      const card = el('div', 'card');
      card.appendChild(el('div', 'muted', 'Waiting for XCLane tool output…'));
      shell.appendChild(card);
    }
    root.appendChild(shell);
    return;
  }

  if (sc.ok === false && sc.error) {
    renderErrorCard(shell, sc);
    root.appendChild(shell);
    return;
  }

  const tool = state.toolName ?? sc.tool;
  const data = sc.data;
  const summaryText = typeof sc.summary === 'string' ? sc.summary : '';

  if (tool === 'xclane_status' && data && typeof data === 'object') {
    renderStatusDashboard(shell, data as AnyRecord);
  } else if (
    (tool === 'xclane_build' || tool === 'xclane_test' || tool === 'xclane_run')
    && data && typeof data === 'object'
    && (data as AnyRecord).jobId
  ) {
    renderJobCard(shell, summaryText, data as AnyRecord);
  } else if (
    (tool === 'xclane_build' || tool === 'xclane_test' || tool === 'xclane_run')
    && data && typeof data === 'object'
  ) {
    shell.appendChild(renderBuildSummaryCard(summaryText, data as AnyRecord));
  } else if (tool === 'xclane_job' && data !== undefined) {
    renderJobCard(shell, summaryText, data as AnyRecord);
  } else if (tool === 'xclane_doctor' && data && typeof data === 'object') {
    renderDoctorCard(shell, data as AnyRecord);
  } else {
    renderGenericDataCard(shell, summaryText, data ?? sc);
  }

  root.appendChild(shell);
}

function applyHostContext(ctx: AnyRecord | undefined) {
  if (!ctx) return;
  if (ctx.theme === 'light' || ctx.theme === 'dark') {
    applyDocumentTheme(ctx.theme);
  }
  if (ctx.styles?.variables) {
    applyHostStyleVariables(ctx.styles.variables);
  }
}

app.ontoolinput = (params) => {
  const ctx = app.getHostContext() as AnyRecord | undefined;
  const toolFromCtx = ctx?.toolInfo?.tool?.name;
  if (typeof toolFromCtx === 'string' && toolFromCtx) {
    state.toolName = toolFromCtx;
  }
  state.toolArgs = (params?.arguments as AnyRecord) ?? {};
  state.running = true;
  state.runningStartedAt = Date.now();
  state.runningJobs = [];
  state.runningLogLines = [];
  render();
  const pollable = state.toolName === 'xclane_build'
    || state.toolName === 'xclane_test'
    || state.toolName === 'xclane_run'
    || state.toolName === 'xclane_lanes'
    || state.toolName === 'xclane_slots';
  if (pollable) {
    startRunningPoll();
  }
};

app.ontoolresult = (result) => {
  applyToolResult(result as AnyRecord);
};

app.ontoolcancelled = () => {
  stopRunningPoll();
  state.running = false;
  state.isError = true;
  state.fallbackText = 'Tool execution was cancelled.';
  render();
};

app.onhostcontextchanged = (ctx) => {
  applyHostContext(ctx as AnyRecord);
};

render();

void app.connect().then(() => {
  const ctx = app.getHostContext() as AnyRecord | undefined;
  applyHostContext(ctx);
  const toolFromCtx = ctx?.toolInfo?.tool?.name;
  if (typeof toolFromCtx === 'string' && toolFromCtx && !state.toolName) {
    state.toolName = toolFromCtx;
  }
  render();
});
