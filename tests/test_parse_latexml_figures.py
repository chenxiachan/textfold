"""LaTeXML teasers wrapped in ltx_note (such as IEEEtran's ltx_role_aftertitle), non-<figure> figures/tables
(inline-downgraded <span/div class="ltx_figure|ltx_table"> with <span class="ltx_caption">), and caption-only
figures/tables whose picture or tabular was placed in an adjacent sibling (\\captionof{figure}, \\captionof{table},
split teasers) are preserved as normal figure/table blocks, while plain front-matter footnotes and theorem boxes
stay untouched.

Run from the repo root:
    python3 -m unittest tests.test_parse_latexml_figures
"""
import unittest

from textfold.parse import parse

META = {"id": "2612.00001", "title": "A Study"}


class ParseLatexmlFiguresTest(unittest.TestCase):
    def test_aftertitle_note_with_minipage_and_split_span_figure(self):
        html = """
        <article class="ltx_document">
        <h1 class="ltx_title ltx_title_document">A Study</h1>
        <div class="ltx_authors">Jane Doe<sup>*</sup></div>
        <div id="abstract1" class="ltx_abstract">
          <h6 class="ltx_title ltx_title_abstract">Abstract</h6>
          <p id="abstract1.1" class="ltx_p">Abstract text here.</p>
        </div>
        <span id="id2" class="ltx_note ltx_role_aftertitle"><sup class="ltx_note_mark">†</sup>
          <span class="ltx_note_outer"><span class="ltx_note_content"><sup class="ltx_note_mark">†</sup>
            <span class="ltx_note_type">aftertitle: </span>
            <span id="id2.1" class="ltx_inline-logical-block ltx_minipage ltx_align_middle" style="width:345.0pt;">
              <span id="p1" class="ltx_para">
                <img src="2612.00001v1/teaser.png" id="g1" class="ltx_graphics" width="476" height="224" alt="[Uncaptioned image]">
              </span>
              <span id="S0.F1" class="ltx_figure ltx_align_center">
                <span class="ltx_caption"><span class="ltx_tag ltx_tag_figure">Fig. 1: </span>
                  <span class="ltx_text ltx_font_bold">Main teaser.</span> See Fig. <a href="#S1.F2" class="ltx_ref">2</a>.
                </span>
              </span>
            </span>
          </span></span>
        </span>
        <section id="S1" class="ltx_section">
          <h2 class="ltx_title ltx_title_section">1 Introduction</h2>
          <div class="ltx_para"><p id="S1.p1" class="ltx_p">As shown in Fig. <a href="#S0.F1" class="ltx_ref">1</a>.</p></div>
          <figure id="S1.F2" class="ltx_figure">
            <img src="2612.00001v1/fig2.png"/>
            <figcaption class="ltx_caption"><span class="ltx_tag">Fig. 2:</span> Overview.</figcaption>
          </figure>
        </section>
        </article>
        """
        doc = parse(html, dict(META))
        figs = [b for b in doc["blocks"] if b["k"] == "fig"]
        self.assertEqual([f["id"] for f in figs], ["S0.F1", "S1.F2"])
        fig1 = figs[0]
        self.assertEqual(fig1["kind"], "figure")
        self.assertEqual(fig1["label"], "Fig. 1")
        self.assertEqual(fig1["cap"], "S0.F1.cap")
        self.assertEqual(fig1["chunk"], "abstract")
        self.assertIn("2612.00001v1/teaser.png", fig1["html"])
        self.assertNotIn("aftertitle", fig1["html"])
        self.assertIn("2612.00001v1/teaser.png", doc["images"])
        # No raw block leaked for the unwrapped note or chrome
        self.assertEqual([b for b in doc["blocks"] if b["k"] == "raw"], [])
        # Cross-references work in both directions
        edges = {(e["f"], e["t"]) for e in doc["edges"]}
        self.assertIn(("S1.p1", "S0.F1.cap"), edges)
        self.assertIn(("S0.F1.cap", "S1.F2.cap"), edges)

    def test_aftertitle_before_abstract_attaches_to_first_chunk(self):
        html = """
        <article class="ltx_document">
        <h1 class="ltx_title ltx_title_document">A Study</h1>
        <span id="id1" class="ltx_note ltx_role_aftertitle"><sup class="ltx_note_mark">†</sup>
          <span class="ltx_note_outer"><span class="ltx_note_content"><sup class="ltx_note_mark">†</sup>
            <span class="ltx_note_type">aftertitle: </span>
            <span class="ltx_para"><object type="image/svg+xml" data="teaser.svg"></object></span>
            <span id="S0.F1" class="ltx_figure"><span class="ltx_caption"><span class="ltx_tag">Fig. 1:</span> Title teaser.</span></span>
          </span></span>
        </span>
        <div class="ltx_abstract"><h6>Abstract</h6><p id="abs1" class="ltx_p">Summary.</p></div>
        <section id="S1" class="ltx_section"><h2 class="ltx_title">1 Intro</h2><p id="S1.p1" class="ltx_p">Body.</p></section>
        </article>
        """
        doc = parse(html, dict(META))
        figs = [b for b in doc["blocks"] if b["k"] == "fig"]
        self.assertEqual(len(figs), 1)
        self.assertEqual(figs[0]["id"], "S0.F1")
        self.assertEqual(figs[0]["chunk"], "abstract")
        self.assertIn('src="teaser.svg"', figs[0]["html"])
        self.assertIn("teaser.svg", doc["images"])

    def test_plain_text_aftertitle_and_author_footnote_with_icon_stay_skipped(self):
        html = """
        <article class="ltx_document">
        <h1 class="ltx_title ltx_title_document">A Study</h1>
        <div class="ltx_abstract"><h6>Abstract</h6><p id="abs1" class="ltx_p">Summary.</p></div>
        <span id="fn1" class="ltx_note ltx_role_affiliationnotice">
          <span class="ltx_note_outer"><span class="ltx_note_content">
            <img src="orcid.png" width="12" height="12"/>University Lab.
          </span></span>
        </span>
        <span id="at1" class="ltx_note ltx_role_aftertitle">
          <span class="ltx_note_outer"><span class="ltx_note_content">
            <span class="ltx_note_type">aftertitle: </span>Published at Conf 2026.
          </span></span>
        </span>
        <section id="S1" class="ltx_section"><h2 class="ltx_title">1 Intro</h2><p id="S1.p1" class="ltx_p">Body.</p></section>
        </article>
        """
        doc = parse(html, dict(META))
        self.assertEqual([b for b in doc["blocks"] if b["k"] in ("fig", "raw")], [])
        self.assertEqual(list(doc["units"].keys()), ["abs1", "S1.p1"])

    def test_captionof_split_figures_and_tables_in_body(self):
        html = """
        <article class="ltx_document">
        <section id="S1" class="ltx_section">
          <h2 class="ltx_title">1 Method</h2>
          <div class="ltx_para"><p id="S1.p1" class="ltx_p">Prose before figure.</p></div>
          <div class="ltx_para"><p class="ltx_p"><img src="panel_a.png"/></p></div>
          <div class="ltx_para"><p class="ltx_p"><img src="panel_b.png"/></p></div>
          <div class="ltx_para">
            <figure id="S1.F1" class="ltx_figure">
              <figcaption class="ltx_caption"><span class="ltx_tag">Figure 1:</span> Two stacked panels.</figcaption>
            </figure>
          </div>
          <div class="ltx_align_center">
            <div id="S1.T1" class="ltx_table">
              <div class="ltx_caption"><span class="ltx_tag">Table 1:</span> Caption above tabular.</div>
            </div>
            <div class="ltx_para">
              <table class="ltx_tabular"><tr><td>Method</td><td>Score</td></tr></table>
            </div>
          </div>
          <div class="ltx_minipage">
            <span id="S1.F2" class="ltx_figure">
              <span class="ltx_caption"><span class="ltx_tag">Figure 2:</span> Caption above picture.</span>
            </span>
            <span class="ltx_para"><svg width="40" height="20"><text>SVG</text></svg></span>
          </div>
        </section>
        </article>
        """
        doc = parse(html, dict(META))
        figs = {b["id"]: b for b in doc["blocks"] if b["k"] == "fig"}
        self.assertEqual(list(figs.keys()), ["S1.F1", "S1.T1", "S1.F2"])
        self.assertIn("panel_a.png", figs["S1.F1"]["html"])
        self.assertIn("panel_b.png", figs["S1.F1"]["html"])
        self.assertLess(figs["S1.F1"]["html"].index("panel_a.png"), figs["S1.F1"]["html"].index("panel_b.png"))
        self.assertEqual(figs["S1.T1"]["kind"], "table")
        self.assertEqual(figs["S1.T1"]["label"], "Table 1")
        self.assertIn("<table", figs["S1.T1"]["html"])
        self.assertIn("<svg", figs["S1.F2"]["html"])
        # Prose paragraph stays untouched as a normal text unit
        self.assertIn("S1.p1", doc["units"])
        self.assertEqual([b for b in doc["blocks"] if b["k"] == "raw"], [])

    def test_boundaries_do_not_steal_prose_other_figures_or_break_theorems(self):
        html = """
        <article class="ltx_document">
        <section id="S1" class="ltx_section">
          <h2 class="ltx_title">1 Analysis</h2>
          <div class="ltx_para"><p id="S1.p1" class="ltx_p">Inline image <img src="inline.png"/> in prose.</p></div>
          <figure id="S1.F1" class="ltx_figure">
            <figcaption class="ltx_caption"><span class="ltx_tag">Figure 1:</span> Bare caption.</figcaption>
          </figure>
          <div class="ltx_para"><figure id="S1.F2" class="ltx_figure"><img src="f2.png"/></figure></div>
          <figure id="S1.F3" class="ltx_figure">
            <figcaption class="ltx_caption"><span class="ltx_tag">Figure 3:</span> Another bare caption.</figcaption>
          </figure>
          <div id="Thm1" class="ltx_theorem ltx_theorem_proposition">
            <h6 class="ltx_title ltx_title_theorem"><span class="ltx_tag">Proposition 1</span></h6>
            <div class="ltx_para"><p id="Thm1.p1" class="ltx_p">A theorem body.</p></div>
          </div>
        </section>
        </article>
        """
        doc = parse(html, dict(META))
        figs = {b["id"]: b for b in doc["blocks"] if b["k"] == "fig"}
        self.assertEqual(list(figs.keys()), ["S1.F1", "S1.F2", "S1.F3"])
        self.assertNotIn("inline.png", figs["S1.F1"]["html"])
        self.assertNotIn("f2.png", figs["S1.F3"]["html"])
        self.assertIn("f2.png", figs["S1.F2"]["html"])
        # Theorem box is still a box block, not walked as a plain wrapper
        boxes = [b for b in doc["blocks"] if b["k"] == "box"]
        self.assertEqual([b["id"] for b in boxes], ["Thm1"])
        self.assertEqual(doc["units"]["Thm1.p1"]["env"]["kind"], "proposition")


if __name__ == "__main__":
    unittest.main()
