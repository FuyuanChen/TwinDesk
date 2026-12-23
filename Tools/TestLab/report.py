"""Self-contained, offline report. Test messages and values are always escaped."""
from html import escape

LABEL = {"PASS": "通过", "FAIL": "失败", "SKIP": "跳过", "TIMEOUT": "超时", "UNVERIFIED": "未验证"}


def card(item):
    status = item["status"]
    checks = "".join(f"<li>{escape(s)}</li>" for s in item.get("checks", []))
    metrics = "".join(f'<span>{escape(m["name"])} <b>{m["value"]} {escape(m["unit"])}</b></span>'
                      for m in item.get("metrics", []))
    total = item.get("checks_total", 0)
    note = "，展示前 100 条" if total > 100 else ""
    detail = f'<details><summary>查看 {total} 条通过记录{note}</summary><ol>{checks}</ol></details>' if checks else ""
    reason = f'<p>{escape(item["reason"])}</p>' if item["reason"] else ""
    duration = f'{item["seconds"]:.2f} 秒' if "seconds" in item else ""
    return (f'<section><div class="{status}">{LABEL[status]}</div>'
            f'<div><strong>{escape(item["title"])}</strong>{reason}<div class="metrics">{metrics}</div>{detail}</div>'
            f'<small>{duration}</small></section>')


def render(data):
    summary = "".join(f'<div><span>{LABEL[k]}</span><b class="{k}">{n}</b></div>' for k, n in data["summary"].items())
    cards = "".join(card(r) for r in data["results"] if r["status"] != "UNVERIFIED")
    manual = "".join(card(r) for r in data["results"] if r["status"] == "UNVERIFIED")
    return f"""<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<title>TwinDesk · 单机测试</title><style>
*{{box-sizing:border-box}}body{{margin:0;background:#f4f7f8;color:#142c34;font:15px/1.6 system-ui,sans-serif}}
main{{max-width:940px;padding:36px 20px;margin:auto}}p,small,footer{{color:#4d6571;margin:4px 0}}h1{{margin:12px 0 0}}
h2{{margin-top:30px;font-size:19px}}header{{display:flex;justify-content:space-between;gap:10px;flex-wrap:wrap}}
section{{display:grid;grid-template-columns:72px 1fr 80px;gap:10px;padding:15px;background:white;border-bottom:1px solid #e2e8ec}}
section small{{text-align:right}}section>div:first-child{{font-weight:650}}
.PASS{{color:#067252}}.FAIL,.TIMEOUT{{color:#bc3727}}.SKIP{{color:#805207}}.UNVERIFIED{{color:#596c7d}}
.count{{display:grid;grid-template-columns:repeat(5,1fr);margin:24px 0;gap:6px}}
.count div{{background:white;padding:12px;border-radius:10px;text-align:center}}.count b{{display:block;font-size:24px}}
.metrics{{display:flex;gap:6px;flex-wrap:wrap}}.metrics span{{background:#eff4f8;font-size:13px;padding:3px 8px;border-radius:5px;margin-top:6px}}
summary{{cursor:pointer;color:#276884;margin-top:8px}}li,footer{{font-size:13px;overflow-wrap:anywhere}}footer{{margin-top:25px}}
@media(max-width:580px){{section{{grid-template-columns:54px 1fr;padding:12px}}section small{{grid-column:2;text-align:left}}.count div{{font-size:12px;padding:7px 2px}}}}
</style><main><header><b>TwinDesk · {escape(data.get('version', '未知版本'))}</b><small>{data["started"]}</small></header>
<h1>单机自动测试 <span class="{data['status']}">{LABEL[data['status']]}</span></h1>
<p>{data["profile"]} · {data['platform']} {data["os_version"]} · {data["machine"]} · {data["seconds"]:.1f} 秒 · 种子 {data["seed"]}</p>
<div class="count">{summary}</div>
<p>按测试组统计。组内跳过项另列。自动测试通过只代表已执行项目通过。</p>
<h2>本次执行结果</h2>{cards}
<p>回环延迟从 A 端发送算到 B 端解码。故障耗时从施加故障算到存活端退出。两者均不包含真实 USB 和桌面响应。</p>
<h2>仍需人工验收</h2>{manual}
<footer>Swift 源码 SHA-256　{data.get("sources_sha256","无")}<br>报告仅包含测试标签、计算结果和环境摘要。</footer></main></html>"""
