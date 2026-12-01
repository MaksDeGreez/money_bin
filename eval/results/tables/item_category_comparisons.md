# Item category comparisons

| Dimension | Run A | Run B | Items | Macro F1 pp | Accuracy pp | Top-3 pp | p (top-1) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| declared | 20261201T111624Z-mlx-qwen3-vl-8b-instruct-4bit-items | 20261130T233241Z-decisions-jev-1.14-items | 775 | 6.7 [-5.3, 19.9] | 2.3 [-0.5, 5.2] | -2.2 [-4.2, -0.7] | 0.136 |
| declared | 20261201T112115Z-decisions-jev-1.14-items | 20261201T111624Z-mlx-qwen3-vl-8b-instruct-4bit-items | 775 | 2.5 [-7.3, 9.8] | 3.6 [1.4, 5.7] | 0.0 [0.0, 0.0] | <0.001 |
| declared | 20261201T112156Z-combined-learned-items | 20261130T233241Z-decisions-jev-1.14-items | 775 | 14.7 [1.2, 27.2] | 4.6 [-0.3, 8.1] | -3.4 [-6.3, -1.1] | <0.001 |
| declared | 20261201T112156Z-combined-learned-items | 20261201T111624Z-mlx-qwen3-vl-8b-instruct-4bit-items | 775 | 8.1 [-0.7, 20.0] | 2.3 [-2.5, 6.0] | -1.2 [-4.0, 1.3] | 0.060 |
| declared | 20261201T112157Z-mlx-qwen3-vl-8b-instruct-4bit-items | 20261130T233241Z-decisions-jev-1.14-items | 775 | 0.1 [-12.2, 10.2] | -7.7 [-10.7, -4.9] | -2.6 [-4.8, -0.9] | <0.001 |
| declared | 20261201T112157Z-mlx-qwen3-vl-8b-instruct-4bit-items | 20261201T111624Z-mlx-qwen3-vl-8b-instruct-4bit-items | 775 | -6.6 [-9.9, -4.9] | -10.1 [-12.7, -7.6] | -0.4 [-1.4, 0.8] | <0.001 |
| declared | 20261201T134755Z-trained-item-tfidf-e5-logreg-items | 20261130T233241Z-decisions-jev-1.14-items | 775 | -6.7 [-14.4, 5.7] | 2.5 [-1.7, 5.9] | -2.3 [-5.0, -0.4] | 0.107 |
| declared | 20261201T134755Z-trained-item-tfidf-e5-logreg-items | 20261201T111624Z-mlx-qwen3-vl-8b-instruct-4bit-items | 775 | -13.4 [-25.2, 1.6] | 0.1 [-4.1, 3.9] | -0.1 [-2.2, 1.6] | 1.000 |

Run A minus run B in percentage points on the items both runs scored, 95% interval from resampling receipts; p = McNemar's exact test on per-item top-1 correctness.
