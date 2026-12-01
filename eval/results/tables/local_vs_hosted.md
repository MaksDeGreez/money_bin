# Local against hosted

| Run | Backend | Model | Photos | Receipts | Total % | Item F1 % | Seconds mean | Seconds median | Seconds p90 | $ per receipt | $ per 1,000 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 20261118T121850Z-mlx-qwen2.5-vl-7b-instruct-4bit | mlx | mlx-community/Qwen2.5-VL-7B-Instruct-4bit | full | 20 | 70.0 [50.0, 90.0] | 53.5 [0.0, 85.7] | 68.48 | 32.47 | 183.54 | n/a | n/a |
| 20261118T124148Z-mlx-qwen2.5-vl-7b-instruct-4bit | mlx | mlx-community/Qwen2.5-VL-7B-Instruct-4bit | crops | 20 | 80.0 [65.0, 95.0] | 36.9 [0.0, 56.1] | 39.33 | 20.22 | 88.29 | n/a | n/a |
| 20261118T125458Z-mlx-qwen3-vl-8b-instruct-4bit | mlx | mlx-community/Qwen3-VL-8B-Instruct-4bit | full | 20 | 100.0 [100.0, 100.0] | 80.0 [48.3, 90.9] | 34.64 | 30.62 | 49.00 | n/a | n/a |
| 20261201T121811Z-mlx-qwen3-vl-8b-instruct-4bit | mlx | mlx-community/Qwen3-VL-8B-Instruct-4bit | full | 106 | 93.8 [78.9, 100.0] | 39.5 [31.9, 47.5] | 37.14 | 30.87 | 56.75 | n/a | n/a |
| 20261201T132354Z-mlx-qwen3-vl-8b-instruct-4bit | mlx | mlx-community/Qwen3-VL-8B-Instruct-4bit | full | 41 | 97.6 [92.7, 100.0] | n/a | 34.30 | 27.60 | 41.70 | n/a | n/a |
| 20261118T130634Z-mlx-qwen3-vl-8b-instruct-4bit | mlx | mlx-community/Qwen3-VL-8B-Instruct-4bit | crops | 20 | 95.0 [85.0, 100.0] | 70.3 [45.7, 86.5] | 30.10 | 19.81 | 42.14 | n/a | n/a |
| 20261118T150427Z-openrouter-claude-haiku-5.5 | openrouter | anthropic/claude-haiku-5.5 | full | 20 | 95.0 [85.0, 100.0] | 100.0 [100.0, 100.0] | 9.78 | 8.80 | 17.54 | 0.001700 | 1.6995 |
| 20261201T111623Z-openrouter-claude-haiku-5.5 | openrouter | anthropic/claude-haiku-5.5 | full | 147 | 91.2 [83.3, 98.2] | 87.7 [80.5, 93.5] | 11.26 | 8.95 | 26.54 | 0.001998 | 1.9976 |
| 20261201T141916Z-openrouter-claude-haiku-5.5 | openrouter | anthropic/claude-haiku-5.5 | full | 147 | 100.0 [100.0, 100.0] | 97.4 [94.8, 99.2] | 9.64 | 8.59 | 17.21 | 0.001695 | 1.6952 |
| 20261201T114400Z-openrouter-claude-haiku-5.5 | openrouter | anthropic/claude-haiku-5.5 | crops | 147 | 89.5 [80.3, 96.6] | 82.1 [73.6, 89.9] | 10.35 | 8.13 | 25.24 | 0.001615 | 1.6147 |
| 20261201T155749Z-openrouter-claude-haiku-5.5 | openrouter | anthropic/claude-haiku-5.5 | crops | 147 | 94.7 [87.9, 100.0] | 96.5 [93.4, 98.6] | 9.32 | 7.88 | 15.55 | 0.001436 | 1.4356 |
| 20261118T144058Z-openrouter-claude-sonnet-4.6 | openrouter | anthropic/claude-sonnet-4.6 | full | 20 | 95.0 [85.0, 100.0] | 78.5 [35.2, 100.0] | 7.62 | 7.22 | 12.26 | 0.016393 | 16.3932 |
| 20261118T150203Z-openrouter-claude-sonnet-5.5 | openrouter | anthropic/claude-sonnet-5.5 | full | 20 | 100.0 [100.0, 100.0] | 100.0 [100.0, 100.0] | 7.15 | 5.81 | 11.90 | 0.020249 | 20.2486 |
| 20261201T120927Z-openrouter-claude-sonnet-5.5 | openrouter | anthropic/claude-sonnet-5.5 | full | 65 | 98.2 [94.4, 100.0] | 89.9 [70.3, 100.0] | 7.65 | 5.90 | 10.83 | 0.022674 | 22.6743 |
| 20261201T170836Z-openrouter-claude-sonnet-5.5 | openrouter | anthropic/claude-sonnet-5.5 | full | 65 | 100.0 [100.0, 100.0] | 90.9 [74.6, 100.0] | 7.30 | 5.95 | 11.77 | 0.021897 | 21.8966 |
| 20261118T143838Z-openrouter-gpt-4.1-mini | openrouter | openai/gpt-4.1-mini | full | 20 | 90.0 [75.0, 100.0] | 50.0 [28.6, 81.8] | 6.92 | 6.74 | 9.29 | 0.001421 | 1.4214 |
| 20261118T150743Z-openrouter-gpt-6-luna | openrouter | openai/gpt-6-luna | full | 20 | 100.0 [100.0, 100.0] | 59.0 [39.1, 91.7] | 18.92 | 18.68 | 28.49 | 0.001555 | 1.5545 |
| 20261201T111623Z-openrouter-gpt-6-luna | openrouter | openai/gpt-6-luna | full | 147 | 94.7 [88.4, 100.0] | 88.1 [82.1, 93.3] | 21.41 | 17.92 | 34.85 | 0.001690 | 1.6896 |
| 20261201T155749Z-openrouter-gpt-6-luna | openrouter | openai/gpt-6-luna | full | 147 | 94.7 [88.7, 100.0] | 90.5 [85.3, 94.5] | 28.85 | 26.63 | 48.45 | 0.001520 | 1.5197 |
| 20261118T151403Z-openrouter-gpt-6-luna-pro | openrouter | openai/gpt-6-luna-pro | full | 20 | 95.0 [85.0, 100.0] | 44.8 [8.3, 84.0] | 37.15 | 29.89 | 57.85 | 0.002678 | 2.6781 |
| 20261118T143102Z-openrouter-qwen3-vl-235b-a22b-instruct | openrouter | qwen/qwen3-vl-235b-a22b-instruct | full | 20 | 40.0 [20.0, 60.0] | 80.0 [27.0, 97.6] | 22.76 | 18.13 | 33.66 | 0.001994 | 1.9938 |

Accuracy in percent with 95% intervals; seconds per receipt over answered receipts; dollars as reported by the hosted service (n/a for a local backend).
