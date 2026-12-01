# Auto-accept: precision at coverage

| Run | Model | Items | P at 10% % | P at 25% % | P at 50% % | P at 75% % | P at 90% % | P at 100% % | Coverage at P >= 95% % | Min confidence |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 20261201T145109Z-combined-learned-items | combined:learned | 775 | 100.0 | 99.5 | 99.5 | 99.3 | 98.0 | 92.5 | 97.2 | 0.444 |
| 20261201T145109Z-trained-item-tfidf-e5-logreg-items | item-tfidf-e5-logreg | 775 | 98.7 | 99.5 | 99.7 | 99.1 | 96.4 | 91.1 | 92.5 | 0.315 |
| 20261201T144431Z-mlx-qwen3-vl-8b-instruct-4bit-items | mlx-community/Qwen3-VL-8B-Instruct-4bit | 775 | 86.7 | 86.7 | 83.5 | 88.5 | 90.6 | 89.3 | 0.0 | n/a |
| 20261201T145117Z-mlx-qwen3-vl-8b-instruct-4bit-items | mlx-community/Qwen3-VL-8B-Instruct-4bit | 775 | 90.5 | 90.5 | 90.5 | 88.6 | 85.8 | 82.6 | 0.0 | n/a |
| 20261201T144942Z-decisions-jev-1.14-items | typesafe/jev-1.14 | 775 | 100.0 | 100.0 | 100.0 | 98.6 | 95.0 | 92.1 | 90.5 | 0.620 |
| 20261201T145029Z-decisions-jev-1.14-items | typesafe/jev-1.14 | 775 | 100.0 | 100.0 | 99.5 | 98.5 | 97.5 | 94.5 | 99.0 | 0.330 |

Precision (percent) of the top category when only the most confident items are kept, at each coverage; the last columns give the largest coverage at which the precision stays at or above 95%, and the confidence threshold that reaches it.
