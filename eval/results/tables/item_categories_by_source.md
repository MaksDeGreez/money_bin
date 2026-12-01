# Item categories by source

| Run | Model | Source | Items | Macro F1 % | Accuracy % | Top-3 % | ECE % | Brier |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 20261201T112156Z-combined-learned-items | combined:learned | combined | 775 | 72.2 [58.4, 87.2] | 92.5 [88.1, 96.3] | 96.0 [93.0, 98.3] | 3.4 [2.6, 5.7] | 0.041 [0.027, 0.057] |
| 20261201T134755Z-trained-item-tfidf-e5-logreg-items | item-tfidf-e5-logreg | model | 775 | 50.7 [44.7, 58.7] | 90.3 [86.3, 93.6] | 97.0 [94.5, 98.9] | 37.0 [34.4, 40.0] | 0.210 [0.193, 0.228] |
| 20261201T111624Z-mlx-qwen3-vl-8b-instruct-4bit-items | mlx-community/Qwen3-VL-8B-Instruct-4bit | memory | 350 | 80.0 [79.9, 100.0] | 99.7 [99.0, 100.0] | 99.7 [99.0, 100.0] | 6.3 [5.4, 7.0] | 0.008 [0.005, 0.015] |
| 20261201T111624Z-mlx-qwen3-vl-8b-instruct-4bit-items | mlx-community/Qwen3-VL-8B-Instruct-4bit | model | 425 | 61.2 [47.9, 73.3] | 82.4 [76.6, 86.7] | 95.1 [90.7, 97.8] | 16.3 [12.1, 21.1] | 0.165 [0.121, 0.210] |
| 20261201T112157Z-mlx-qwen3-vl-8b-instruct-4bit-items | mlx-community/Qwen3-VL-8B-Instruct-4bit | model | 775 | 57.5 [45.6, 69.7] | 80.1 [76.5, 83.8] | 96.8 [94.6, 98.6] | 18.5 [15.3, 22.2] | 0.188 [0.155, 0.223] |
| 20261130T233241Z-decisions-jev-1.14-items | typesafe/jev-1.14 | model | 775 | 57.4 [49.0, 66.6] | 87.9 [85.5, 89.8] | 99.4 [98.7, 99.9] | 4.1 [2.9, 6.2] | 0.074 [0.060, 0.089] |
| 20261201T112115Z-decisions-jev-1.14-items | typesafe/jev-1.14 | model | 775 | 66.6 [54.8, 74.5] | 93.8 [91.5, 95.8] | 97.2 [95.0, 98.7] | 7.7 [6.1, 9.5] | 0.064 [0.053, 0.076] |

The same metrics split by the source of each prediction (memory, model, decision, combined, or none for an item without a prediction); percent with 95% intervals from resampling receipts.
