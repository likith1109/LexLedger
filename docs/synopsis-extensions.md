# Synopsis extensions tracked separately

The requirement specification and numbered FR/NFR matrix remain the baseline. A working local
checkpoint does not imply legal admissibility, statutory compliance or production readiness.

| Extension | Delivered | Remaining evidence / decision |
|---|---|---|
| External Merkle anchoring/public testnet | No | Local custody chains and SHA reports only. Requires Merkle batch design, independent timestamp/signing trust, anchoring receipts, proofs and key lifecycle. No external network transaction is fabricated. |
| Legal admissibility certificate | No | Technical integrity report is unsigned and reports a snapshot; legal acceptance is not asserted. |
| Full RAG/legal-domain BERT | No | Trained six-topic semantic embeddings and small supervised synthetic classifiers demonstrate limited retrieval/NLP. No InLegalBERT/Transformers/PyTorch inference or real-law evaluation is claimed. |
| Arbitrary natural-language SQL | No | Explicit supported intents compile to parameterized queries over approved views in read-only caller transactions. Unsupported language/SQL is rejected. |
| Case-wide arbitrary bitemporality | No | Hearing dates have effective/recorded history and exact source versions. Other entities do not acquire fabricated temporal history. |
| General anomaly/forgery detection | No | Pending date conflicts and OCR text diffs are advisory; no general forgery classifier or unexplained-change legal reasoning. |
| Citation graph and vectors in Mongo | Partial | Source-backed citations and trained topic embeddings computed during retrieval; no persistent citation graph, vector index or distributed ANN service. |
| Production multi-tenant deployment | No | Existing five-role case/document RLS is local project scope. Organization tenancy, operational TLS/key lifecycle, rate/traffic load and independent recovery remain open. |
