# Item category comparisons

| Dimension | Run A | Run B | Items | Macro F1 pp | Accuracy pp | Top-3 pp | p (top-1) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| declared | 20261201T144431Z-mlx-qwen3-vl-8b-instruct-4bit-items | 20261201T144942Z-decisions-jev-1.14-items | 775 | 0.9 [-11.7, 9.8] | -2.8 [-5.0, -0.5] | -1.8 [-3.9, -0.3] | 0.032 |
| declared | 20261201T145029Z-decisions-jev-1.14-items | 20261201T144431Z-mlx-qwen3-vl-8b-instruct-4bit-items | 775 | 5.9 [-3.2, 11.7] | 5.2 [3.2, 7.3] | 0.0 [0.0, 0.0] | <0.001 |
| declared | 20261201T145109Z-combined-learned-items | 20261201T144431Z-mlx-qwen3-vl-8b-instruct-4bit-items | 775 | 6.9 [3.7, 20.6] | 3.2 [0.6, 5.7] | -1.2 [-3.8, 1.2] | 0.003 |
| declared | 20261201T145109Z-combined-learned-items | 20261201T144942Z-decisions-jev-1.14-items | 775 | 7.8 [-3.7, 21.9] | 0.4 [-2.7, 3.0] | -3.0 [-5.9, -0.9] | 0.813 |
| declared | 20261201T145109Z-trained-item-tfidf-e5-logreg-items | 20261201T144431Z-mlx-qwen3-vl-8b-instruct-4bit-items | 775 | -6.0 [-11.6, 7.9] | 1.8 [-2.2, 5.4] | -0.3 [-2.7, 1.7] | 0.231 |
| declared | 20261201T145109Z-trained-item-tfidf-e5-logreg-items | 20261201T144942Z-decisions-jev-1.14-items | 775 | -5.1 [-14.2, 10.3] | -1.0 [-4.4, 2.3] | -2.1 [-4.8, 0.1] | 0.484 |
| declared | 20261201T145117Z-mlx-qwen3-vl-8b-instruct-4bit-items | 20261201T144431Z-mlx-qwen3-vl-8b-instruct-4bit-items | 775 | -4.5 [-7.8, -3.0] | -6.7 [-9.4, -4.1] | -0.4 [-1.3, 0.6] | <0.001 |
| declared | 20261201T145117Z-mlx-qwen3-vl-8b-instruct-4bit-items | 20261201T144942Z-decisions-jev-1.14-items | 775 | -3.6 [-16.2, 4.6] | -9.5 [-12.6, -6.9] | -2.2 [-4.4, -0.6] | <0.001 |

Run A minus run B in percentage points on the items both runs scored, 95% interval from resampling receipts; p = McNemar's exact test on per-item top-1 correctness.
