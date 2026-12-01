# Item categories by source

| Run | Model | Source | Items | Macro F1 % | Accuracy % | Top-3 % | ECE % | Brier |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 20261201T145109Z-combined-learned-items | combined:learned | combined | 775 | 68.9 [58.5, 83.5] | 92.5 [89.1, 95.4] | 96.1 [93.4, 98.5] | 4.6 [3.7, 6.1] | 0.039 [0.029, 0.050] |
| 20261201T145109Z-trained-item-tfidf-e5-logreg-items | item-tfidf-e5-logreg | model | 775 | 56.0 [51.0, 70.5] | 91.1 [87.4, 94.2] | 97.0 [94.4, 99.1] | 32.5 [29.7, 35.4] | 0.174 [0.159, 0.191] |
| 20261201T144431Z-mlx-qwen3-vl-8b-instruct-4bit-items | mlx-community/Qwen3-VL-8B-Instruct-4bit | memory | 350 | 100.0 [100.0, 100.0] | 100.0 [100.0, 100.0] | 100.0 [100.0, 100.0] | 6.5 [5.9, 7.0] | 0.006 [0.005, 0.006] |
| 20261201T144431Z-mlx-qwen3-vl-8b-instruct-4bit-items | mlx-community/Qwen3-VL-8B-Instruct-4bit | model | 425 | 57.5 [46.7, 66.8] | 80.5 [75.6, 84.8] | 95.1 [91.1, 97.8] | 18.2 [14.0, 23.2] | 0.182 [0.140, 0.232] |
| 20261201T145117Z-mlx-qwen3-vl-8b-instruct-4bit-items | mlx-community/Qwen3-VL-8B-Instruct-4bit | model | 775 | 57.4 [47.6, 66.1] | 82.6 [78.7, 86.3] | 96.9 [94.6, 98.5] | 16.0 [12.6, 20.0] | 0.164 [0.130, 0.202] |
| 20261201T144942Z-decisions-jev-1.14-items | typesafe/jev-1.14 | model | 775 | 61.0 [52.1, 73.6] | 92.1 [89.7, 93.9] | 99.1 [98.3, 99.6] | 3.1 [2.0, 4.9] | 0.059 [0.047, 0.073] |
| 20261201T145029Z-decisions-jev-1.14-items | typesafe/jev-1.14 | model | 775 | 67.8 [56.8, 74.1] | 94.5 [91.8, 96.5] | 97.3 [95.1, 98.8] | 7.2 [6.1, 8.5] | 0.044 [0.034, 0.055] |

The same metrics split by the source of each prediction (memory, model, decision, combined, or none for an item without a prediction); percent with 95% intervals from resampling receipts.
