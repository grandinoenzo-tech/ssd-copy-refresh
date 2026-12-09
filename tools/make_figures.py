"""Generates the case-study charts as SVG using only the Python standard library (English edition).

Reads the anonymized CSVs in data/ and writes the SVGs to docs/figures/.
    python make_figures.py              (with a "Figure N." title on each chart)
    python make_figures.py --no-title   (without the title line)
"""
import csv
import math
import os
import sys
from datetime import date, timedelta

AQUI = os.path.dirname(os.path.abspath(__file__))
# funciona na pasta do artigo (03_manuscrito/figuras) e no repositorio publicado (ferramentas/)
_cands = [os.path.join(AQUI, "..", "data"), os.path.join(AQUI, "..", "..", "02_evidencias", "dados"), os.path.join(AQUI, "..", "dados")]
DADOS = os.path.normpath(next((c for c in _cands if os.path.isdir(c)), _cands[0]))
SAIDA = os.path.normpath(os.path.join(AQUI, "..", "docs", "figures"))

TINTA = "#1f2328"
CINZA = "#8c959f"
GRADE = "#d0d7de"
COR_A = "#0b6bcb"   # destaque
COR_B = "#c2410c"   # contraste
EN = True
SEM_TITULO = "--no-title" in sys.argv   # para documentos que ja trazem a legenda (Word/LaTeX)


def L(pt, en):
    return en if EN else pt


FONTE = "font-family='Helvetica, Arial, sans-serif'"


def ler(nome):
    with open(os.path.join(DADOS, nome), encoding="utf-8") as f:
        linhas = [l for l in f if not l.startswith("#")]
    return list(csv.DictReader(linhas, delimiter=";"))


def svg(nome, w, h, corpo):
    if EN:
        pass
    if SEM_TITULO:
        import re as _re
        corpo = _re.sub(r"<text[^>]*>(?:Figura|Figure) \d+\.[^<]*</text>\s?", "", corpo, count=1)
        nome = nome.replace(".svg", "_st.svg")
    os.makedirs(SAIDA, exist_ok=True)
    with open(os.path.join(SAIDA, nome), "w", encoding="utf-8") as f:
        f.write(f"<svg xmlns='http://www.w3.org/2000/svg' width='{w}' height='{h}' viewBox='0 0 {w} {h}' {FONTE}>\n")
        f.write(f"<rect width='{w}' height='{h}' fill='white'/>\n")
        f.write(corpo)
        f.write("</svg>\n")
    print("  " + nome)


def texto(x, y, t, tam=12, ancora="start", cor=TINTA, peso="normal", rot=None):
    r = f" transform='rotate({rot} {x} {y})'" if rot is not None else ""
    t = t.replace("&", "&amp;").replace("<", "&lt;")
    return f"<text x='{x:.1f}' y='{y:.1f}' font-size='{tam}' text-anchor='{ancora}' fill='{cor}' font-weight='{peso}'{r}>{t}</text>\n"


def eixo_log(x0, y0, x1, y1, vmin, vmax, marcas, rotulo):
    """Eixo Y logaritmico: devolve (svg, funcao valor->y)."""
    lmin, lmax = math.log10(vmin), math.log10(vmax)
    f = lambda v: y1 - (math.log10(max(v, vmin)) - lmin) / (lmax - lmin) * (y1 - y0)
    s = ""
    for m in marcas:
        y = f(m)
        s += f"<line x1='{x0}' y1='{y:.1f}' x2='{x1}' y2='{y:.1f}' stroke='{GRADE}' stroke-width='1'/>\n"
        s += texto(x0 - 6, y + 4, f"{m:,}".replace(",", "."), 11, "end", CINZA)
    s += texto(16, (y0 + y1) / 2, rotulo, 12, "middle", TINTA, rot=-90)
    return s, f


# --- Figura 1: leitura por idade do dado
def fig1():
    rows = ler("report_read_by_age.csv")
    w, h, x0, y0, x1, y1 = 720, 380, 80, 40, 700, 300
    s, fy = eixo_log(x0, y0, x1, y1, 10, 5000, [10, 30, 100, 300, 1000, 3000], L("Leitura sequencial (MB/s, escala log)", "Sequential read (MB/s, log scale)"))
    n = len(rows); bw = (x1 - x0) / n
    for i, r in enumerate(rows):
        vmin, vmax = float(r["mean_mb_s_min"]), float(r["mean_mb_s_max"])
        v = (vmin + vmax) / 2
        x = x0 + i * bw + bw * 0.2
        cor = COR_A if "hora" in r["month_written"] else (COR_B if v < 500 else CINZA)
        s += f"<rect x='{x:.1f}' y='{fy(v):.1f}' width='{bw * 0.6:.1f}' height='{y1 - fy(v):.1f}' fill='{cor}'/>\n"
        rot = f"{int(vmin)}" if vmin == vmax else f"{int(vmin)}-{int(vmax)}"
        s += texto(x + bw * 0.3, fy(v) - 6, rot, 11, "middle")
        if r["slowest_file_mb_s"]:
            yp = fy(float(r["slowest_file_mb_s"]))
            s += f"<line x1='{x:.1f}' y1='{yp:.1f}' x2='{x + bw * 0.6:.1f}' y2='{yp:.1f}' stroke='{TINTA}' stroke-width='2' stroke-dasharray='4 3'/>\n"
        s += texto(x + bw * 0.3, y1 + 18, r["month_written"].replace("2026-", "").replace(" a ", "–").replace(" to ", "–").replace("gravado na hora", L("gravado na hora", "just written")), 11, "middle")
    s += texto(x0, 24, L("Figura 1. Velocidade de leitura por mês de gravação do dado (09–10/11/2026)", "Figure 1. Read speed by month the data was written (Nov 9–10, 2026)"), 13, peso="bold")
    s += texto(x0, 350, L("Barras: média do grupo. Traço: pior arquivo do grupo. Meses = mês em que o dado foi gravado (2026).", "Bars: group mean. Dash: slowest file of the group. Month = month the data was written (2026)."), 11, cor=CINZA)
    svg("fig1_read_by_age.svg", w, h, s)


# --- Figura 2: mesmo arquivo antes e depois da troca por copia
def fig2():
    rows = ler("report_before_after_phase2.csv")
    w, h, x0, y0, x1, y1 = 720, 400, 80, 50, 700, 300
    s, fy = eixo_log(x0, y0, x1, y1, 10, 5000, [10, 30, 100, 300, 1000, 3000], L("Leitura sequencial (MB/s, escala log)", "Sequential read (MB/s, log scale)"))
    n = len(rows); gw = (x1 - x0) / n
    for i, r in enumerate(rows):
        a = (float(r["before_mb_s_min"]) + float(r["before_mb_s_max"])) / 2
        d = float(r["after_mb_s"])
        gx = x0 + i * gw
        for j, (v, cor, rot) in enumerate([(a, COR_B, f"{r['before_mb_s_min']}–{r['before_mb_s_max']}"), (d, COR_A, r["after_mb_s"])]):
            x = gx + gw * (0.15 + j * 0.36)
            s += f"<rect x='{x:.1f}' y='{fy(v):.1f}' width='{gw * 0.32:.1f}' height='{y1 - fy(v):.1f}' fill='{cor}'/>\n"
            s += texto(x + gw * 0.16, fy(v) - 6, rot, 10, "middle")
        nome = r["file"]
        if len(nome) > 22:
            nome = nome[:20] + "…"
        s += texto(gx + gw / 2, y1 + 16, nome, 10, "middle")
        s += texto(gx + gw / 2, y1 + 30, L("gravado ", "written ") + r["written_on"][5:].replace("-", "/")[::-1].replace("/", "-", 0)[::-1], 9, "middle", CINZA)
    s += f"<rect x='{x0}' y='{h - 38}' width='12' height='12' fill='{COR_B}'/>" + texto(x0 + 18, h - 28, L("antes (dado original, gravado em março/abril)", "before (original data, written in March/April)"), 11)
    s += f"<rect x='{x0 + 330}' y='{h - 38}' width='12' height='12' fill='{COR_A}'/>" + texto(x0 + 348, h - 28, L("depois da troca por cópia (12/11/2026)", "after copy-based replacement (Nov 12, 2026)"), 11)
    s += texto(x0, 28, L("Figura 2. Mesmo arquivo, mesmo conteúdo (SHA-256 igual): antes e depois da renovação por cópia", "Figure 2. Same file, same content (identical SHA-256): before and after copy-based refresh"), 13, peso="bold")
    svg("fig2_before_after.svg", w, h, s)


# --- Figura 5: resets do controlador por semana, com marcos
def fig3():
    rows = ler("events_per_day.csv")
    por = {}
    for r in rows:
        d = date.fromisoformat(r["date"])
        seg = d - timedelta(days=d.weekday())
        a = por.setdefault(seg, [0, 0])
        a[0] += int(r["resets_stornvme_129"]); a[1] += int(r["io_over_30s_system_volume"])
    ini = date(2026, 8, 3); fim = date(2026, 11, 30)
    semanas = []
    d = ini
    while d <= fim:
        semanas.append(d); d += timedelta(days=7)
    w, h, x0, y0, x1, y1 = 760, 400, 70, 50, 740, 290
    vmax = max(max(por.get(s_, [0, 0])[0] for s_ in semanas), 1)
    teto = 10 * math.ceil(vmax / 10)
    fy = lambda v: y1 - v / teto * (y1 - y0)
    s = ""
    for m in range(0, teto + 1, 10):
        s += f"<line x1='{x0}' y1='{fy(m):.1f}' x2='{x1}' y2='{fy(m):.1f}' stroke='{GRADE}'/>" + texto(x0 - 6, fy(m) + 4, str(m), 11, "end", CINZA)
    s += texto(16, (y0 + y1) / 2, L("Resets do controlador (stornvme 129) por semana", "Controller resets (stornvme 129) per week"), 12, "middle", rot=-90)
    bw = (x1 - x0) / len(semanas)
    for i, sm in enumerate(semanas):
        v = por.get(sm, [0, 0])[0]
        x = x0 + i * bw
        cor = COR_B if sm < date(2026, 11, 10) else COR_A
        if v:
            s += f"<rect x='{x + bw * 0.15:.1f}' y='{fy(v):.1f}' width='{bw * 0.7:.1f}' height='{y1 - fy(v):.1f}' fill='{cor}'/>" + texto(x + bw / 2, fy(v) - 4, str(v), 10, "middle")
        if i % 2 == 0:
            s += texto(x + bw / 2, y1 + 16, sm.strftime(L("%d/%m", "%m/%d")), 10, "middle", CINZA)
    def marco(dia, letra):
        x = x0 + ((dia - ini).days / 7) * bw
        return (f"<line x1='{x:.1f}' y1='{y0 - 2}' x2='{x:.1f}' y2='{y1}' stroke='{TINTA}' stroke-dasharray='3 3'/>"
                f"<circle cx='{x:.1f}' cy='{y0 - 10}' r='8' fill='{TINTA}'/>" + texto(x, y0 - 6, letra, 10, "middle", "white", "bold"))
    s += marco(date(2026, 11, 3), "A")
    s += marco(date(2026, 11, 11), "B")
    s += marco(date(2026, 11, 20), "C")
    s += texto(x0, 22, L("Figura 5. Resets do SSD por semana (início do log em 08/08/2026)", "Figure 5. SSD controller resets per week (log starts Aug 8, 2026)"), 13, peso="bold")
    s += texto(x0, 326, L("A = diagnóstico e limpeza de espaço (03/11); B = início da renovação por cópia (11/11); C = vigia instalada (20/11).", "A = diagnosis and space cleanup (Nov 3); B = copy-based refresh starts (Nov 11); C = watchdog installed (Nov 20)."), 11)
    s += texto(x0, 344, L("Semana = segunda-feira indicada. Vermelho: antes da renovação. Azul: depois. Nenhum reset de 25/11 a 04/12/2026.", "Week = Monday shown. Red: before the refresh. Blue: after. No resets from Nov 25 to Dec 4, 2026."), 11, cor=CINZA)
    s += texto(x0, 360, L("A limpeza de espaço, a troca de slot e a redução de escrita de fundo ocorreram na mesma época (ver Ameaças à validade).", "Space cleanup, an M.2 slot change and less background writing happened in the same period (see Threats to validity)."), 11, cor=CINZA)
    svg("fig5_resets_per_week.svg", w, h, s)


# --- Figura 4: vigia, % de arquivos velhos lentos e GB renovados por dia
def fig4():
    saude = [r for r in ler("watch_health.csv") if r["mode"] in ("Check", "Watch-check") and r["measured"] != "0"]
    ren = ler("watch_refreshed_per_day.csv")
    ini = date(2026, 11, 19); fim = date(2026, 12, 5)
    dias = (fim - ini).days
    w, h, x0, y0, x1, y1 = 760, 400, 70, 50, 690, 290
    fx = lambda d: x0 + (d - ini).days / dias * (x1 - x0)
    s = ""
    # barras: GB renovados por dia (eixo direito, 0-50)
    gtet = 50
    fg = lambda v: y1 - v / gtet * (y1 - y0)
    for r in ren:
        d = date.fromisoformat(r["date"]); v = float(r["gb_replaced"])
        x = fx(d)
        s += f"<rect x='{x + 2:.1f}' y='{fg(v):.1f}' width='{(x1 - x0) / dias - 4:.1f}' height='{y1 - fg(v):.1f}' fill='{GRADE}'/>\n"
    for m in range(0, gtet + 1, 10):
        s += texto(x1 + 8, fg(m) + 4, str(m), 11, "start", CINZA)
    s += texto(x1 + 52, (y0 + y1) / 2, L("GB renovados no dia (barras)", "GB refreshed per day (bars)"), 12, "middle", CINZA, rot=90)
    # linha: % lentos
    fy = lambda v: y1 - v / 40 * (y1 - y0)
    for m in range(0, 41, 10):
        s += f"<line x1='{x0}' y1='{fy(m):.1f}' x2='{x1}' y2='{fy(m):.1f}' stroke='{GRADE}' stroke-dasharray='2 3'/>" + texto(x0 - 6, fy(m) + 4, f"{m}%", 11, "end", CINZA)
    s += texto(16, (y0 + y1) / 2, L("Arquivos velhos lentos (< 300 MB/s) na amostra", "Old files reading < 300 MB/s (daily sample)"), 12, "middle", rot=-90)
    pts = []
    for r in saude:
        dt = r["date"]; d = date.fromisoformat(dt[:10]); hh = int(dt[11:13]) / 24 if len(dt) >= 13 else 0.5
        x = fx(d) + hh * (x1 - x0) / dias; y = fy(float(r["slow_pct"]))
        pts.append((x, y, r["slow_pct"]))
    s += "<polyline fill='none' stroke='" + COR_A + "' stroke-width='2.5' points='" + " ".join(f"{x:.1f},{y:.1f}" for x, y, _ in pts) + "'/>\n"
    for x, y, v in pts:
        s += f"<circle cx='{x:.1f}' cy='{y:.1f}' r='4' fill='{COR_A}'/>" + texto(x, y - 8, v.replace(".0", "").replace(".", L(",", ".")) + "%", 10, "middle", COR_A)
    lim = fy(5)
    s += f"<line x1='{x0}' y1='{lim:.1f}' x2='{x1}' y2='{lim:.1f}' stroke='{COR_B}' stroke-dasharray='5 3'/>" + texto(x0 + 4, lim - 4, L("limite de ação: 5%", "action threshold: 5%"), 10, cor=COR_B)
    d = ini
    while d <= fim:
        if (d - ini).days % 2 == 0:
            s += texto(fx(d), y1 + 16, d.strftime(L("%d/%m", "%m/%d")), 10, "middle", CINZA)
        d += timedelta(days=1)
    s += texto(x0, 28, L("Figura 4. Vigia: saúde medida (linha) e volume renovado por dia (barras), 19/11–04/12/2026", "Figure 4. Watchdog: measured health (line) and data refreshed per day (bars), Nov 19–Dec 4, 2026"), 13, peso="bold")
    s += texto(x0, 330, L("De 29/11 em diante, o dado renovado no começo de novembro volta a passar de 30 dias, e a amostra passa a incluir", "From Nov 29 on, data refreshed in early November is older than 30 days again, and the sample includes files"), 11, cor=CINZA)
    s += texto(x0, 346, L("arquivos que a vigia não pode trocar (hardlinks de bibliotecas Python, WindowsApps). Ver Resultados e Limitações.", "the watchdog cannot replace (hard-linked Python libraries, WindowsApps). See Results and Limitations."), 11, cor=CINZA)
    svg("fig4_watch_health_and_volume.svg", w, h, s)


# --- Figura 3: fluxo da troca segura de um arquivo
def fig5():
    passos = [
        (L("1. Guardas", "1. Guards"), L("atributos, hardlinks = 1, EA = 0,\nacesso exclusivo, espaço livre", "attributes, hard links = 1, no EA,\nexclusive access, free space")),
        (L("2. Cópia", "2. Copy"), L("arquivo.~refresh.tmp em LBAs novos\n(hash SHA-256 calculado na leitura)", "file.~refresh.tmp on new LBAs\n(SHA-256 computed while reading)")),
        (L("3. Conferência", "3. Verify"), L("relê a cópia sem cache\n(FILE_FLAG_NO_BUFFERING) e compara", "re-read the copy uncached\n(FILE_FLAG_NO_BUFFERING) and compare")),
        (L("4. Flush por grupo", "4. Group flush"), L("um flush a cada 128 MB;\nreset do SSD no grupo = descarta tudo", "one flush per 128 MB;\nSSD reset in the group = discard all")),
        (L("5. Troca atômica", "5. Atomic swap"), L("ReplaceFile: original vira\narquivo.~refresh.bak; FileId conferido", "ReplaceFile: original becomes\nfile.~refresh.bak; FileId checked")),
        (L("6. Datas e ADS", "6. Times and ADS"), L("restaura e confere datas;\nfluxos alternativos preservados", "restore and verify timestamps;\nalternate data streams kept")),
        (L("7. Fechamento adiado", "7. Deferred close"), L("o .bak só é apagado no ciclo\nseguinte, depois de conferido", "the .bak is deleted only in the\nnext cycle, after re-checking")),
    ]
    w, h = 760, 460
    s = texto(30, 28, L("Figura 3. Troca segura de um arquivo (substituir_por_copia.ps1)", "Figure 3. Safe replacement of one file (substituir_por_copia.ps1)"), 13, peso="bold")
    bx, bw, bh, gap = 60, 300, 46, 12
    for i, (t, d) in enumerate(passos):
        col = i // 4; lin = i % 4
        x = bx + col * 360; y = 50 + lin * (bh + gap + 40)
        s += f"<rect x='{x}' y='{y}' width='{bw}' height='{bh + 30}' rx='6' fill='white' stroke='{COR_A}' stroke-width='1.5'/>\n"
        s += texto(x + 12, y + 20, t, 12, peso="bold", cor=COR_A)
        for k, l in enumerate(d.split("\n")):
            s += texto(x + 12, y + 40 + k * 15, l, 11)
        if lin < 3 and i < len(passos) - 1:
            s += f"<line x1='{x + bw / 2}' y1='{y + bh + 30}' x2='{x + bw / 2}' y2='{y + bh + gap + 40 - 2}' stroke='{CINZA}' stroke-width='1.5' marker-end='url(#seta)'/>\n"
    s = "<defs><marker id='seta' viewBox='0 0 10 10' refX='9' refY='5' markerWidth='7' markerHeight='7' orient='auto'><path d='M0,0 L10,5 L0,10 z' fill='" + CINZA + "'/></marker></defs>\n" + s
    # do passo 4 (fim da 1a coluna) para o passo 5 (topo da 2a coluna), pelo corredor entre as colunas
    y4 = 50 + 3 * (bh + gap + 40) + (bh + 30) / 2; y5 = 50 + (bh + 30) / 2; xc = bx + bw + 30
    s += f"<polyline points='{bx + bw},{y4} {xc},{y4} {xc},{y5} {bx + 360 - 2},{y5}' fill='none' stroke='{CINZA}' stroke-width='1.5' marker-end='url(#seta)'/>\n"
    s += texto(30, h - 16, L("Qualquer divergência (hash, tamanho, FileId, ChangeTime) descarta a cópia e mantém o original; falhas graves criam a trava PARADA.", "Any mismatch (hash, size, FileId, ChangeTime) discards the copy and keeps the original; serious failures set a persistent stop lock."), 11, cor=CINZA)
    svg("fig3_safe_swap.svg", w, h, s)


if __name__ == "__main__":
    print("Gerando figuras em " + SAIDA)
    fig1(); fig2(); fig3(); fig4(); fig5()
