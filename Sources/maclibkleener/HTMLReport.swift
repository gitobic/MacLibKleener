import Foundation

/// Renders a single self-contained HTML file. The candidate data is embedded as
/// JSON and the page builds itself, so grouped and flat views share one source.
enum HTMLReport {
    static func render(_ report: Report, json: String) -> String {
        // Keep the payload from terminating the script element early.
        let payload = json.replacingOccurrences(of: "<", with: "\\u003c")

        let tiers = Tier.allCases.sorted { $0.order < $1.order }
        let tierMeta = tiers.map { tier in
            """
            {"key":"\(tier.rawValue)","title":"\(escape(tier.title))","blurb":"\(escape(tier.blurb))"}
            """
        }.joined(separator: ",")

        let quarantineCount = report.candidates.filter(\.quarantinable).count
        let quarantineSize = report.candidates.filter(\.quarantinable).reduce(0) { $0 + $1.sizeBytes }

        let fdaBanner = report.hasFullDiskAccess ? "" : """
        <div class="banner">
          <strong>Partial scan.</strong> This run did not have Full Disk Access, so macOS hid
          parts of ~/Library (Mail, Safari, Messages and similar). Those paths are listed under
          <em>Unreadable</em> and were not judged. For a complete scan, grant Full Disk Access to
          your terminal in System Settings → Privacy &amp; Security → Full Disk Access, then rerun.
        </div>
        """

        let ageBanner = report.ageContext.informative ? "" : """
        <div class="banner">
          <strong>File dates carry no signal on this machine.</strong> Nothing under ~/Library is older
          than \(Format.age(report.ageContext.floorDays)) — the system was installed or migrated then, which rewrote every
          timestamp, so the \(report.options.staleDays)-day staleness test can never match. Every finding below rests on
          app attribution instead: whether any installed app, installer receipt, vendor or launchd
          entry claims the item. Dates are still shown, and anything written more recently than that
          floor is treated as in-use.
        </div>
        """

        let unscannedRows = report.unscanned.map { item in
            "<tr><td class=\"path\">\(escape(item.displayPath))</td><td>\(escape(item.reason))</td></tr>"
        }.joined()

        let unscannedSection = report.unscanned.isEmpty ? "" : """
        <section class="card">
          <h2>Not scanned <span class="count">\(report.unscanned.count)</span></h2>
          <p class="blurb">Directories that could not be read at all. Nothing here was judged either way.</p>
          <table class="plain"><thead><tr><th>Path</th><th>Reason</th></tr></thead><tbody>\(unscannedRows)</tbody></table>
        </section>
        """

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>MacLibKleener report</title>
        <style>
        :root {
          --bg: #f6f7f9; --surface: #ffffff; --text: #1a1d21; --muted: #6b7280;
          --border: #e2e5ea; --accent: #2563eb; --shadow: 0 1px 3px rgba(16,24,40,.06);
          --likelyOrphan: #b45309; --safe: #047857; --possibleOrphan: #6d28d9;
          --keep: #64748b; --unknown: #9ca3af; --banner: #fef3c7; --bannerText: #7c2d12;
        }
        @media (prefers-color-scheme: dark) {
          :root:not([data-theme="light"]) {
            --bg: #0f1115; --surface: #171a21; --text: #e6e8eb; --muted: #9aa3af;
            --border: #262b34; --accent: #60a5fa; --shadow: none;
            --likelyOrphan: #fbbf24; --safe: #34d399; --possibleOrphan: #c4b5fd;
            --keep: #94a3b8; --unknown: #6b7280; --banner: #78350f; --bannerText: #fde68a;
          }
        }
        :root[data-theme="dark"] {
          --bg: #0f1115; --surface: #171a21; --text: #e6e8eb; --muted: #9aa3af;
          --border: #262b34; --accent: #60a5fa; --shadow: none;
          --likelyOrphan: #fbbf24; --safe: #34d399; --possibleOrphan: #c4b5fd;
          --keep: #94a3b8; --unknown: #6b7280; --banner: #78350f; --bannerText: #fde68a;
        }
        * { box-sizing: border-box; }
        body {
          margin: 0; padding: 32px 20px 80px; background: var(--bg); color: var(--text);
          font: 15px/1.5 -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
        }
        .wrap { max-width: 1440px; margin: 0 auto; }
        h1 { font-size: 26px; margin: 0 0 4px; letter-spacing: -0.01em; }
        .sub { color: var(--muted); margin: 0 0 24px; font-size: 14px; }
        .banner {
          background: var(--banner); color: var(--bannerText); border-radius: 10px;
          padding: 14px 16px; margin-bottom: 20px; font-size: 14px;
        }
        .tiles { display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr)); gap: 12px; margin-bottom: 24px; }
        .tile { background: var(--surface); border: 1px solid var(--border); border-radius: 12px; padding: 14px 16px; box-shadow: var(--shadow); }
        .tile .n { font-size: 24px; font-weight: 600; letter-spacing: -0.02em; }
        .tile .l { color: var(--muted); font-size: 12px; text-transform: uppercase; letter-spacing: .04em; margin-top: 2px; }
        .card { background: var(--surface); border: 1px solid var(--border); border-radius: 12px; padding: 18px 20px; margin-bottom: 16px; box-shadow: var(--shadow); }
        .card h2 { font-size: 17px; margin: 0 0 4px; display: flex; align-items: center; gap: 10px; }
        .count { font-size: 12px; font-weight: 500; color: var(--muted); border: 1px solid var(--border); border-radius: 20px; padding: 2px 9px; }
        .blurb { color: var(--muted); font-size: 13.5px; margin: 0 0 14px; }
        .dot { width: 9px; height: 9px; border-radius: 50%; display: inline-block; }
        .tablewrap { overflow-x: auto; }
        /* Fixed layout so the evidence column cannot starve the path column;
           below min-width the wrapper scrolls rather than crushing anything. */
        table { border-collapse: collapse; width: 100%; min-width: 1080px; font-size: 13.5px; table-layout: fixed; }
        th.tiercol   { width: 116px; }
        th.pathcol   { width: 30%; }
        th.catcol    { width: 104px; }
        th.sizecol   { width: 82px; }
        th.datecol   { width: 106px; }
        th.ownercol  { width: 132px; }
        th { text-align: left; font-weight: 600; color: var(--muted); font-size: 12px;
             text-transform: uppercase; letter-spacing: .04em; padding: 6px 10px; border-bottom: 1px solid var(--border); white-space: nowrap; }
        th.sortable { cursor: pointer; user-select: none; }
        th.sortable:hover { color: var(--accent); }
        td { padding: 8px 10px; border-bottom: 1px solid var(--border); vertical-align: top; }
        tr:last-child td { border-bottom: none; }
        /* Break long paths only where they genuinely overflow, not per-character. */
        .path { font-family: ui-monospace, "SF Mono", Menlo, monospace; font-size: 12.5px;
                word-break: normal; overflow-wrap: anywhere; line-height: 1.35; }
        .num { text-align: right; white-space: nowrap; font-variant-numeric: tabular-nums; }
        .why { color: var(--muted); font-size: 12.5px; }
        .why li { margin: 1px 0; }
        .why ul { margin: 0; padding-left: 16px; }
        .flag { display: inline-block; font-size: 11px; font-weight: 600; border-radius: 5px; padding: 1px 6px; border: 1px solid currentColor; white-space: nowrap; }
        .controls { display: flex; flex-wrap: wrap; gap: 10px; align-items: center; margin-bottom: 18px; }
        input[type=search], select {
          background: var(--surface); color: var(--text); border: 1px solid var(--border);
          border-radius: 8px; padding: 7px 11px; font-size: 14px; font-family: inherit;
        }
        input[type=search] { min-width: 240px; flex: 1; }
        button {
          background: var(--surface); color: var(--text); border: 1px solid var(--border);
          border-radius: 8px; padding: 7px 13px; font-size: 14px; cursor: pointer; font-family: inherit;
        }
        button.on { background: var(--accent); border-color: var(--accent); color: #fff; }
        .empty { color: var(--muted); font-size: 13.5px; font-style: italic; }
        footer { color: var(--muted); font-size: 12.5px; margin-top: 28px; }
        </style>
        </head>
        <body>

        <div class="wrap">
          <h1>MacLibKleener</h1>
          <p class="sub">
            \(escape(report.scanRoot)) · scanned \(stamp(report.generatedAt)) ·
            \(report.candidates.count) items · \(report.installedAppCount) installed apps cross-referenced ·
            stale threshold \(report.options.staleDays) days
          </p>

          \(ageBanner)
          \(fdaBanner)

          <div class="tiles">
            <div class="tile"><div class="n">\(Format.bytes(report.reclaimableSize))</div><div class="l">Reclaimable</div></div>
            <div class="tile"><div class="n" style="color:var(--likelyOrphan)">\(report.candidates.filter { $0.tier == .likelyOrphan }.count)</div><div class="l">Likely orphaned · \(Format.bytes(report.totalSize(.likelyOrphan)))</div></div>
            <div class="tile"><div class="n" style="color:var(--safe)">\(report.candidates.filter { $0.tier == .safe }.count)</div><div class="l">Regenerable · \(Format.bytes(report.totalSize(.safe)))</div></div>
            <div class="tile"><div class="n" style="color:var(--possibleOrphan)">\(report.candidates.filter { $0.tier == .possibleOrphan }.count)</div><div class="l">Needs review · \(Format.bytes(report.totalSize(.possibleOrphan)))</div></div>
            <div class="tile"><div class="n">\(quarantineCount)</div><div class="l">In quarantine script · \(Format.bytes(quarantineSize))</div></div>
          </div>

          <div class="controls">
            <input type="search" id="q" placeholder="Filter by name, path, owner or evidence…">
            <select id="tier"><option value="">All tiers</option></select>
            <select id="cat"><option value="">All categories</option></select>
            <button id="grouped" class="on">Grouped</button>
            <button id="flat">Flat table</button>
          </div>

          <div id="views"></div>
          \(unscannedSection)

          <footer>
            Nothing here has been deleted or moved. Review <code>quarantine.sh</code> alongside this
            report, remove any line you disagree with, then run it — it moves items to a dated folder
            under ~/.maclibkleener/quarantine and writes an undo script.
          </footer>
        </div>

        <script type="application/json" id="data">\(payload)</script>
        <script>
        const report = JSON.parse(document.getElementById('data').textContent);
        const tiers = [\(tierMeta)];
        const items = report.candidates;

        const fmtBytes = n => {
          const u = ['B','KB','MB','GB','TB']; let s = n, i = 0;
          while (s >= 1024 && i < u.length - 1) { s /= 1024; i++; }
          return i === 0 ? s + ' B' : s.toFixed(s >= 100 ? 0 : 1) + ' ' + u[i];
        };
        const fmtDate = d => d ? d.slice(0, 10) : '—';
        const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));

        const catSelect = document.getElementById('cat');
        [...new Set(items.map(i => i.category))].sort().forEach(c => {
          const o = document.createElement('option'); o.value = c; o.textContent = c; catSelect.appendChild(o);
        });

        const tierSelect = document.getElementById('tier');
        tiers.forEach(t => {
          const n = items.filter(i => i.tier === t.key).length;
          const o = document.createElement('option');
          o.value = t.key; o.textContent = `${t.title} (${n})`;
          tierSelect.appendChild(o);
        });

        let mode = 'grouped';
        let sortKey = 'sizeBytes';
        let sortDir = -1;

        const matches = i => {
          const q = document.getElementById('q').value.trim().toLowerCase();
          const c = catSelect.value;
          if (tierSelect.value && i.tier !== tierSelect.value) return false;
          if (c && i.category !== c) return false;
          if (!q) return true;
          return (i.displayPath + ' ' + i.name + ' ' + (i.owner || '') + ' ' + i.evidence.join(' '))
            .toLowerCase().includes(q);
        };

        const rows = list => list.map(i => `
          <tr>
            <td class="path">${esc(i.displayPath)}${i.quarantinable ? ' <span class="flag" style="color:var(--likelyOrphan)">in script</span>' : ''}</td>
            <td>${esc(i.category)}</td>
            <td class="num">${fmtBytes(i.sizeBytes)}</td>
            <td class="num">${fmtDate(i.lastActivity)}</td>
            <td>${esc(i.owner || '—')}</td>
            <td class="why"><ul>${i.evidence.map(e => `<li>${esc(e)}</li>`).join('')}</ul></td>
          </tr>`).join('');

        const head = (withTier) => `
          <thead><tr>
            ${withTier ? '<th class="sortable tiercol" data-k="tier">Tier</th>' : ''}
            <th class="sortable pathcol" data-k="displayPath">Path</th>
            <th class="sortable catcol" data-k="category">Category</th>
            <th class="sortable num sizecol" data-k="sizeBytes">Size</th>
            <th class="sortable num datecol" data-k="lastActivity">Last activity</th>
            <th class="sortable ownercol" data-k="owner">Attributed to</th>
            <th>Evidence</th>
          </tr></thead>`;

        const sorted = list => [...list].sort((a, b) => {
          const x = a[sortKey] ?? '', y = b[sortKey] ?? '';
          if (x === y) return 0;
          return (x > y ? 1 : -1) * sortDir;
        });

        function render() {
          const visible = items.filter(matches);
          const host = document.getElementById('views');

          if (mode === 'flat') {
            const flat = sorted(visible).map(i => ({...i, displayPath: i.displayPath}));
            host.innerHTML = `<section class="card">
              <h2>All findings <span class="count">${visible.length}</span></h2>
              <div class="tablewrap"><table>${head(true)}<tbody>${
                flat.map(i => `<tr>
                  <td><span class="flag" style="color:var(--${i.tier})">${esc(tiers.find(t => t.key === i.tier).title)}</span></td>
                  <td class="path">${esc(i.displayPath)}</td>
                  <td>${esc(i.category)}</td>
                  <td class="num">${fmtBytes(i.sizeBytes)}</td>
                  <td class="num">${fmtDate(i.lastActivity)}</td>
                  <td>${esc(i.owner || '—')}</td>
                  <td class="why"><ul>${i.evidence.map(e => `<li>${esc(e)}</li>`).join('')}</ul></td>
                </tr>`).join('')
              }</tbody></table></div></section>`;
          } else {
            const shown = tiers.filter(t => !tierSelect.value || t.key === tierSelect.value);
            host.innerHTML = shown.map(t => {
              const group = sorted(visible.filter(i => i.tier === t.key));
              const size = group.reduce((s, i) => s + i.sizeBytes, 0);
              return `<section class="card">
                <h2><span class="dot" style="background:var(--${t.key})"></span>${esc(t.title)}
                  <span class="count">${group.length} · ${fmtBytes(size)}</span></h2>
                <p class="blurb">${esc(t.blurb)}</p>
                ${group.length
                  ? `<div class="tablewrap"><table>${head(false)}<tbody>${rows(group)}</tbody></table></div>`
                  : '<p class="empty">Nothing in this tier.</p>'}
              </section>`;
            }).join('');
          }

          host.querySelectorAll('th.sortable').forEach(th => {
            th.onclick = () => {
              const k = th.dataset.k;
              if (k === sortKey) { sortDir *= -1; } else { sortKey = k; sortDir = -1; }
              render();
            };
          });
        }

        document.getElementById('q').oninput = render;
        catSelect.onchange = render;
        tierSelect.onchange = render;
        document.getElementById('grouped').onclick = e => {
          mode = 'grouped'; e.target.classList.add('on');
          document.getElementById('flat').classList.remove('on'); render();
        };
        document.getElementById('flat').onclick = e => {
          mode = 'flat'; e.target.classList.add('on');
          document.getElementById('grouped').classList.remove('on'); render();
        };
        render();
        </script>
        </body>
        </html>
        """
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
