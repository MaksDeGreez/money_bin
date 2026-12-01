"""Service settings, read from environment variables."""

from pathlib import Path
from typing import Literal

from pydantic import Field, SecretStr, field_validator
from pydantic_settings import BaseSettings

DEFAULT_MAX_IMAGE_BYTES = 15 * 1024 * 1024
DEFAULT_MLX_OCR_MODEL = "mlx-community/Qwen3-VL-8B-Instruct-4bit"


class Settings(BaseSettings):
    """All settings of the service.

    Each field maps to an environment variable with the same name in upper case.
    For example, `ocr_backend` is read from `OCR_BACKEND`.
    """

    ocr_backend: str = "stub"
    # The backend that suggests categories for receipt items (`/categorise`), chosen
    # apart from the OCR backend: OCR can run locally while categorisation is hosted,
    # or the other way round.
    categorise_backend: str = "stub"
    # The largest accepted image file, in bytes (`ML_MAX_IMAGE_BYTES`). A phone
    # photo is a few megabytes; 15 MB leaves room for a large HEIC or PNG scan.
    ml_max_image_bytes: int = Field(default=DEFAULT_MAX_IMAGE_BYTES, gt=0)

    # The local MLX backend (OCR_BACKEND=mlx).
    # A Hugging Face model id (downloaded into the Hugging Face cache on first
    # use) or a local folder with MLX weights.
    mlx_ocr_model: str = Field(default=DEFAULT_MLX_OCR_MODEL, min_length=1)
    # The most tokens the model may write for one answer. A receipt with forty
    # items needs about 2,000; a model that keeps repeating a line stops here.
    mlx_ocr_max_tokens: int = Field(default=3072, gt=0)
    # Each photo is scaled down so that its longer side is at most this many
    # pixels before the model sees it. The image-token count grows with the
    # pixel count: a 12-megapixel phone photo would be about 15,000 tokens. At
    # 2048 a phone photo is about 4,000 tokens and a long receipt stays legible.
    mlx_ocr_image_max_side: int = Field(default=2048, ge=256, le=4096)
    # Constrain the model's tokens to the answer's JSON schema (mlx-vlm with
    # llguidance). Turn off only to compare against free generation.
    mlx_ocr_constrained_decoding: bool = True
    # The model that categorises receipt items with CATEGORISE_BACKEND=mlx. Empty means
    # MLX_OCR_MODEL: with OCR_BACKEND=mlx the one loaded model then does both jobs.
    mlx_categorise_model: str | None = None

    # The transaction categoriser's artefact (`python -m categoriser.serving`, outside the
    # repository). Empty: the newest one in ~/Documents/money_bin_data/models/. It always runs
    # here; there is no hosted backend for it.
    transaction_categoriser_model: Path | None = None

    # A calibration file made by `python -m evaluation.item_categories_calibrate`
    # (outside the repository). It maps the categoriser's raw scores to measured
    # precision; it must have been fitted for the configured backend, model and prompt.
    categorise_calibration_file: Path | None = None

    # The hosted backend (OCR_BACKEND=openrouter): a vision model on OpenRouter,
    # reached only through zero-data-retention endpoints (app/backends/openrouter.py).
    # The API key is a secret: `SecretStr` keeps it out of reprs, logs and errors.
    openrouter_api_key: SecretStr | None = None
    # The model id on OpenRouter (for example "vendor/model-name"). No default:
    # the backend refuses to start without one, so no model is picked silently.
    openrouter_ocr_model: str | None = None
    # The model that categorises receipt items with CATEGORISE_BACKEND=openrouter. No
    # default either. Only item names are sent to it.
    openrouter_categorise_model: str | None = None
    # The decision-model categoriser (CATEGORISE_BACKEND=decisions): a decision model on
    # OpenRouter's Decisions API (for example "typesafe/jev-1.14"), through the same
    # zero-retention rules. No default. Only item names and the category text are sent;
    # never use it for transactions (docs/decisions/0016-decision-model-categoriser.md).
    decisions_model: str | None = None
    # "flat": one question per item over every category; "two-stage": the group first, then the
    # category within it.
    decisions_strategy: Literal["flat", "two-stage"] = "flat"
    # Give each item the other item names of its receipt as context (off: one item per request).
    decisions_receipt_context: bool = True
    # The most questions (items) in one request; a request is also cut below the model's
    # long-input threshold (app/categorise/decisions.py).
    decisions_max_questions: int = Field(default=16, ge=1, le=64)
    # Seconds for one receipt: the endpoint list (when it is due to be read
    # again), the call and the repair call together, as a hard deadline. A call
    # is not started with less than 10 seconds left (a repair call: less than
    # the first call took). The default stays under the Rails client's OCR
    # timeout (120 s), so the client never gives up on a call that is still paid.
    openrouter_timeout: float = Field(default=100.0, ge=10, le=600)
    # The most tokens the model may write for one answer (as MLX_OCR_MAX_TOKENS).
    # Higher than the local default: an answer cut at the limit fails its
    # repair pass the same way and is paid twice (ADR 0012, addendum 2026-12-01).
    openrouter_max_tokens: int = Field(default=8192, gt=0)
    # The longer side photos are scaled to before they are sent (as
    # MLX_OCR_IMAGE_MAX_SIDE, with the same default, so a comparison sends the
    # same pixels to both backends).
    openrouter_ocr_image_max_side: int = Field(default=2048, ge=256, le=4096)
    # Ask for the answer in the JSON schema (structured outputs) when the model's
    # zero-retention endpoints support it. Turn off only to compare against free
    # generation, or when a provider refuses the schema.
    openrouter_structured_output: bool = True

    # Batch mode (app/batch/, docs/decisions/0017-ocr-batch-mode.md): many receipts in
    # one provider batch at about half the price. A batch is NOT zero-retention: the
    # photos and answers stay at OpenRouter and the provider until the batch is
    # deleted (at most 30 days). Off unless this is set to true; nothing else turns
    # it on, and no setting of the synchronous path above reaches it.
    openrouter_batch_allow_retention: bool = False
    # The model to read receipts with in a batch (a plain slug whose `:batch`
    # variant exists, for example "vendor/model"). No default.
    openrouter_batch_model: str | None = None
    # The providers a batch may run on, as OpenRouter's endpoint slugs separated
    # by commas (for example "anthropic"). No default: they are named, never picked.
    openrouter_batch_providers: str | None = None

    @field_validator("openrouter_batch_allow_retention", mode="before")
    @classmethod
    def _batch_opt_in_is_explicit(cls, value: object) -> object:
        """Only `true` or `false` (any case): "1", "yes" or "on" do not switch retention on."""
        if isinstance(value, bool):
            return value
        if isinstance(value, str) and value.strip().lower() in ("true", "false"):
            return value.strip().lower() == "true"
        raise ValueError("OPENROUTER_BATCH_ALLOW_RETENTION must be true or false")
