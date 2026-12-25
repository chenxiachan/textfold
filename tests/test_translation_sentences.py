"""JSON-mode models sometimes leak a unit's short-level fields (takeaway, reason, topic) onto the end of `sentences`,
repeat sentences, insert blank entries, or return `sentences` as a plain/JSON string or with non-string items.
assemble() recovers clean 1-to-1 sentences without dropping unique formula/citation markers, joins genuine CJK
sentence splits without stray spaces, and keeps Key evidence on a non-empty sentence when a model merges sentences.

Run from the repo root:
    python3 -m unittest tests.test_translation_sentences
"""
import json
import unittest

from textfold import translate
from textfold.tokens import plain, split_sentences, tokenize_text


def _unit(text, *, ev=(0,), take="Core result", reason="Because it scales", topic="Core result", atoms=None):
    toks = []
    atoms = dict(atoms or {})
    # Split on ⟦aN⟧ placeholders so tests can attach real atoms
    pos = 0
    for part in text.split("⟦"):
        if pos == 0:
            tokenize_text(part, None, toks)
            pos = 1
            continue
        aid, rest = part.split("⟧", 1)
        toks.append({"a": aid})
        tokenize_text(rest, None, toks)
    sents = split_sentences(toks)
    brief = []
    tokenize_text(take, None, brief)
    tn = len(brief)
    if reason:
        brief.append({"t": ".", "s": 1})
        tokenize_text(reason, None, brief)
    brief.append({"t": "."})
    top = []
    tokenize_text(topic, None, top)
    return {
        "id": "abstract1.1",
        "role": "abstract",
        "toks": toks,
        "sents": sents,
        "lad": {"role": "result", "ev": list(ev), "brief": brief, "tn": tn, "topic": top},
    }, atoms


def _sent_texts(z, atoms):
    return [plain(z["toks"][a:b], atoms) for a, b in z["sents"]]


class TranslateSentencesTest(unittest.TestCase):
    def test_strips_leaked_takeaway_reason_topic_from_tail(self):
        u, atoms = _unit(
            "We present MimicNow. It runs ⟦a0⟧ faster and uses ⟦a1⟧ less memory.",
            ev=(1,),
            take="Runs 10x faster with 78.4x less memory",
            reason="Transfers zero-shot to hardware",
            topic="10x faster",
            atoms={
                "a0": {"kind": "math", "alt": r"10\times", "html": "<math/>", "text": ""},
                "a1": {"kind": "math", "alt": r"78.4\times", "html": "<math/>", "text": ""},
            },
        )
        reply = {
            "sentences": [
                "我们提出 MimicNow。",
                "它运行速度快 ⟦a0 $10\\times$⟧ 且显存少 ⟦a1 $78.4\\times$⟧。",
                "速度提升10倍，显存减少78.4倍",
                "可零样本迁移到真机",
                "速度提升10倍",
            ],
            "takeaway": "速度提升10倍，显存减少78.4倍",
            "reason": "可零样本迁移到真机",
            "topic": "速度提升10倍",
        }
        warns = []
        z = translate.assemble(u, reply, atoms, "zh", warns.append)
        self.assertIsNotNone(z)
        self.assertEqual(len(z["sents"]), 2)
        sents = _sent_texts(z, atoms)
        self.assertEqual(sents[0], "我们提出 MimicNow。")
        self.assertEqual(sents[1], "它运行速度快 $10\\times$ 且显存少 $78.4\\times$。")
        self.assertNotIn("可零样本迁移", sents[1])
        self.assertTrue(any("dropped 3" in w for w in warns))

    def test_strips_labeled_english_leaks_and_punctuation_variants(self):
        u, atoms = _unit(
            "First sentence. Second sentence.",
            take="Fast tracking",
            reason="Uses one GPU",
            topic="tracking",
        )
        reply = {
            "sentences": [
                "第一句。",
                "第二句。",
                "English takeaway: Fast tracking.",
                "takeaway：快速跟踪。",
                "reason: 使用单张 GPU！",
                "topic: 跟踪",
            ],
            "takeaway": "快速跟踪",
            "reason": "使用单张 GPU",
            "topic": "跟踪",
        }
        z = translate.assemble(u, reply, atoms, "zh", lambda w: None)
        self.assertEqual(_sent_texts(z, atoms), ["第一句。", "第二句。"])

    def test_strips_whole_list_or_tail_duplicates_and_blank_padding(self):
        u, atoms = _unit("Alpha holds. Beta follows.")
        # Whole-list repeat
        z1 = translate.assemble(
            u,
            {"sentences": ["甲成立。", "乙随之。", "甲成立。", "乙随之。"], "takeaway": "甲乙成立", "reason": "", "topic": "甲乙"},
            atoms, "zh", lambda w: None,
        )
        self.assertEqual(_sent_texts(z1, atoms), ["甲成立。", "乙随之。"])
        # Blank entry before sentences
        z2 = translate.assemble(
            u,
            {"sentences": ["", "甲成立。", "乙随之。"], "takeaway": "甲乙成立", "reason": "", "topic": "甲乙"},
            atoms, "zh", lambda w: None,
        )
        self.assertEqual(_sent_texts(z2, atoms), ["甲成立。", "乙随之。"])
        # Consecutive tail duplicate
        z3 = translate.assemble(
            u,
            {"sentences": ["甲成立。", "乙随之。", "乙随之。"], "takeaway": "甲乙成立", "reason": "", "topic": "甲乙"},
            atoms, "zh", lambda w: None,
        )
        self.assertEqual(_sent_texts(z3, atoms), ["甲成立。", "乙随之。"])

    def test_never_drops_entry_holding_unique_source_atom(self):
        u, atoms = _unit(
            "Intro. Value is ⟦a0⟧.",
            atoms={"a0": {"kind": "math", "alt": "x=1", "html": "<math/>", "text": ""}},
        )
        reply = {
            "sentences": ["引言。", "结果如下。", "取值为 ⟦a0 $x=1$⟧。"],
            "takeaway": "取值为 ⟦a0⟧",
            "reason": "",
            "topic": "取值",
        }
        z = translate.assemble(u, reply, atoms, "zh", lambda w: None)
        self.assertIn("a0", {tk["a"] for tk in z["toks"] if "a" in tk})
        # Genuine CJK overflow joins without inserting a stray ASCII space
        self.assertEqual(_sent_texts(z, atoms)[1], "结果如下。取值为 $x=1$。")

    def test_keeps_exact_count_even_when_sentence_equals_takeaway(self):
        u, atoms = _unit("RLPD compares baselines. SAC uses layer norm.")
        reply = {"sentences": ["RLPD 对比", "采用层归一化的 SAC。"], "takeaway": "RLPD 对比", "reason": "", "topic": "RLPD"}
        warns = []
        z = translate.assemble(u, reply, atoms, "zh", warns.append)
        self.assertEqual(warns, [])
        self.assertEqual(_sent_texts(z, atoms), ["RLPD 对比", "采用层归一化的 SAC。"])

    def test_handles_non_list_or_null_sentence_shapes(self):
        u1, atoms1 = _unit("Single sentence.")
        z_str = translate.assemble(
            u1, {"sentences": "单一句子。", "takeaway": "单句", "reason": "", "topic": "单句"}, atoms1, "zh", lambda w: None
        )
        self.assertEqual(_sent_texts(z_str, atoms1), ["单一句子。"])

        u2, atoms2 = _unit("First sentence. Second sentence.")
        z_json = translate.assemble(
            u2,
            {"sentences": json.dumps(["第一句。", "第二句。"]), "takeaway": "两句", "reason": "", "topic": "两句"},
            atoms2, "zh", lambda w: None,
        )
        self.assertEqual(_sent_texts(z_json, atoms2), ["第一句。", "第二句。"])

        z_null = translate.assemble(
            u2,
            {"sentences": ["第一句。", None, "第二句。"], "takeaway": "两句", "reason": "", "topic": "两句"},
            atoms2, "zh", lambda w: None,
        )
        self.assertEqual(_sent_texts(z_null, atoms2), ["第一句。", "第二句。"])

    def test_merged_sentences_fall_back_to_non_empty_evidence(self):
        u, atoms = _unit("First fact. Key finding here.", ev=(1,))
        reply = {
            "sentences": ["第一事实与关键发现。"],
            "takeaway": "关键发现",
            "reason": "",
            "topic": "关键发现",
        }
        z = translate.assemble(u, reply, atoms, "zh", lambda w: None)
        self.assertIsNotNone(z)
        # Brief alignment should still align against sentence 0 (not empty sentence 1)
        aligned = [tk["m"] for tk in z["lad"]["brief"] if "m" in tk]
        self.assertTrue(aligned)


if __name__ == "__main__":
    unittest.main()
