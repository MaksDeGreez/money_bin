# Auto-accept: precision at coverage

| Run | Model | Items | P at 10% % | P at 25% % | P at 50% % | P at 75% % | P at 90% % | P at 100% % | Coverage at P >= 95% % | Min confidence |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 20261201T112156Z-combined-learned-items | combined:learned | 775 | 100.0 | 100.0 | 99.7 | 99.0 | 97.9 | 92.5 | 96.6 | 0.496 |
| 20261201T134755Z-trained-item-tfidf-e5-logreg-items | item-tfidf-e5-logreg | 775 | 98.8 | 99.5 | 99.7 | 98.3 | 95.3 | 90.3 | 92.3 | 0.301 |
| 20261201T111624Z-mlx-qwen3-vl-8b-instruct-4bit-items | mlx-community/Qwen3-VL-8B-Instruct-4bit | 775 | 88.9 | 88.9 | 85.8 | 89.4 | 91.4 | 90.2 | 0.0 | n/a |
| 20261201T112157Z-mlx-qwen3-vl-8b-instruct-4bit-items | mlx-community/Qwen3-VL-8B-Instruct-4bit | 775 | 90.3 | 90.3 | 90.3 | 88.3 | 84.1 | 80.1 | 0.0 | n/a |
| 20261130T233241Z-decisions-jev-1.14-items | typesafe/jev-1.14 | 775 | 100.0 | 100.0 | 100.0 | 98.3 | 92.2 | 87.9 | 83.2 | 0.740 |
| 20261201T112115Z-decisions-jev-1.14-items | typesafe/jev-1.14 | 775 | 100.0 | 100.0 | 99.3 | 98.5 | 96.3 | 93.8 | 94.6 | 0.420 |

Precision (percent) of the top category when only the most confident items are kept, at each coverage; the last columns give the largest coverage at which the precision stays at or above 95%, and the confidence threshold that reaches it.
