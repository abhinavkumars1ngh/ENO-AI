"""Strict, inference-free device-v1 controls and binary framing."""
import struct
from typing import Annotated, Literal, Union

from pydantic import BaseModel, ConfigDict, Field, TypeAdapter, create_model, model_validator

Id = Annotated[str, Field(min_length=1, max_length=128, pattern=r"^[!-~]+$")]
UInt = Annotated[int, Field(ge=0, le=4294967295)]
StreamId = Annotated[int, Field(ge=1, le=4294967295)]

CAPABILITIES = Literal[
    "audio_pcm",
    "camera_jpeg",
    "local_reminders",
    "apple_health",
    "calendar_planner",
    "echo",
    "text_chat",
    "vision",
    "image_gen",
    "conversation_sync",
    "model_discovery",
]


class Strict(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")


class Hello(Strict):
    protocol_versions: list[Literal[1]] = Field(min_length=1, max_length=1)
    platform: Literal["ios", "android", "macos", "web"]
    capabilities: list[CAPABILITIES] = Field(min_length=1, max_length=16)
    server_id: Id | None = None


class Auth(Strict):
    device_id: Id
    access_token: str = Field(min_length=1, max_length=4096, repr=False)


class AuthOk(Strict):
    status: Literal["ok"]
    device_id: Id
    session_id: Id


class LifeState(Strict):
    mood: str
    energy: float = Field(ge=0, le=1)
    activity: str


class State(Strict):
    state: Literal["idle", "listening", "thinking", "speaking", "looking"]
    life_state: LifeState | None = None
    reason: str | None = None


class AudioStart(Strict):
    stream_id: StreamId
    encoding: Literal["pcm_s16le"]
    sample_rate_hz: Literal[16000, 24000]
    channels: Literal[1]
    frame_ms: Literal[20, 40]


class AudioEnd(Strict):
    stream_id: StreamId
    final_seq: int = Field(ge=-1, le=4294967295)
    reason: Literal["complete", "cancelled", "error"]


class Transcript(Strict):
    text: str
    final: bool


class TextDelta(Transcript):
    seq: UInt


class Interrupt(Strict):
    reason: Literal["barge_in", "user_cancel"]
    ack: Literal[True] | None = None


class PhotoArgs(Strict):
    purpose: str = Field(min_length=1, max_length=500)


class RememberArgs(Strict):
    fact: str = Field(min_length=1, max_length=2000)
    scope: Literal["core_style", "personal", "academic"]


class ForgetArgs(Strict):
    memory_id: Id


class ReminderArgs(Strict):
    title: str = Field(min_length=1, max_length=500)
    at: str = Field(pattern=r"^\d{4}-\d\d-\d\dT.+(?:Z|[+-]\d\d:\d\d)$")
    timezone: str = Field(min_length=1, max_length=100)


class TimeArgs(Strict):
    timezone: str = Field(min_length=1, max_length=100)


class HealthArgs(Strict):
    query: str = Field(min_length=1, max_length=500)
    scope: Literal["summary", "steps", "workouts", "nutrition"]


class PlannerArgs(Strict):
    command: str = Field(min_length=1, max_length=1000)
    operation: Literal["read", "manage"]


TOOL_NAMES = Literal[
    "take_photo",
    "remember",
    "forget",
    "set_reminder",
    "get_time",
    "read_health",
    "manage_planner",
]

TOOL_ARGS = {
    "take_photo": PhotoArgs,
    "remember": RememberArgs,
    "forget": ForgetArgs,
    "set_reminder": ReminderArgs,
    "get_time": TimeArgs,
    "read_health": HealthArgs,
    "manage_planner": PlannerArgs,
}


class ToolRequest(Strict):
    tool_call_id: Id
    name: TOOL_NAMES
    arguments: dict
    expires_at: str = Field(pattern=r"^\d{4}-\d\d-\d\dT.+Z$")

    @model_validator(mode="after")
    def arguments_match(self):
        TOOL_ARGS[self.name].model_validate(self.arguments)
        return self


class ToolResult(Strict):
    tool_call_id: Id
    name: TOOL_NAMES
    status: Literal["ok", "cancelled", "denied", "error"]
    result: dict
    error_code: str | None = None

    @model_validator(mode="after")
    def result_matches(self):
        if self.status != "ok" and self.result:
            raise ValueError("non-success result must be empty")
        if self.status == "ok":
            validate_tool_result(self.name, self.result)
        return self


def validate_tool_result(name, result):
    if name == "take_photo":
        import base64
        import io
        from PIL import Image
        if set(result) != {"image"}:
            raise ValueError("invalid image result")
        img = result["image"]
        if not isinstance(img, dict) or set(img) != {"mime", "width", "height", "data_base64"}:
            raise ValueError("invalid image fields")
        if img["mime"] != "image/jpeg" or any(type(img[k]) is not int or not 1 <= img[k] <= 1024 for k in ("width", "height")):
            raise ValueError("invalid image metadata")
        try:
            raw = base64.b64decode(img["data_base64"], validate=True)
            if len(raw) > 1048576:
                raise ValueError("image too large")
            with Image.open(io.BytesIO(raw)) as image:
                if image.format != "JPEG" or image.size != (img["width"], img["height"]):
                    raise ValueError("image metadata mismatch")
                image.verify()
        except Exception as exc:
            raise ValueError("invalid JPEG") from exc
    else:
        fields = {
            "remember": {"memory_id": str},
            "forget": {"deleted": bool},
            "set_reminder": {"notification_id": str, "scheduled_at": str},
            "get_time": {"now": str, "timezone": str},
            "read_health": {"authorized": bool, "summary": str},
            "manage_planner": {"authorized": bool, "summary": str},
        }[name]
        if set(result) != set(fields) or any(type(result[k]) is not t for k, t in fields.items()):
            raise ValueError("invalid tool result")


class ChatSubmit(Strict):
    text: str = Field(min_length=0, max_length=8000)
    conversation_id: Id | None = None
    model_id: Id | None = None
    persona: str | None = Field(default=None, min_length=1, max_length=64)
    mode: str | None = Field(default=None, min_length=1, max_length=32)
    attachments: list[Id] = Field(default_factory=list, max_length=4)
    want_audio: bool = False
    generate_image: bool = False
    regenerate: bool = False

    @model_validator(mode="after")
    def non_empty_request(self):
        if not self.text.strip() and not self.attachments:
            raise ValueError("chat_submit requires text or attachments")
        return self


class ModelsList(Strict):
    pass


class ModelSelect(Strict):
    model_id: Id


class ConversationSubscribe(Strict):
    conversation_id: Id


class ModelDescriptor(Strict):
    id: Id
    display_name: str = Field(min_length=1, max_length=160)
    runtime: str = Field(min_length=1, max_length=64)
    family: str = Field(min_length=1, max_length=64)
    modality_kind: Literal["llm", "vlm", "stt", "tts", "sts", "image_gen"]
    input_modalities: list[Literal["text", "image", "audio"]] = Field(min_length=1, max_length=3)
    output_modalities: list[Literal["text", "image", "audio"]] = Field(min_length=1, max_length=3)
    context_length: UInt | None = None
    streaming: bool
    audio_streaming: bool
    vision: bool
    image_generation: bool
    status: Literal["unloaded", "loading", "ready", "missing_weights", "missing_runtime", "memory_constrained", "error"]
    available: bool
    estimated_ram_mb: UInt | None = None
    weights_mb: UInt | None = None
    notes: str | None = Field(default=None, max_length=500)


class ModelCapabilities(Strict):
    active_model: str = Field(min_length=1, max_length=128)
    stt_model: str | None = Field(default=None, max_length=128)
    tts_model: str | None = Field(default=None, max_length=128)
    vision_available: bool
    image_generation_available: bool
    stt_available: bool
    tts_available: bool
    models: list[ModelDescriptor] = Field(max_length=64)


class TurnStatus(Strict):
    status: Literal["accepted", "queued", "loading_model", "started", "completed", "cancelled"]
    conversation_id: Id | None = None
    model_id: str | None = Field(default=None, max_length=128)
    queue_position: UInt | None = None
    message_id: UInt | None = None
    ttft_ms: UInt | None = None
    elapsed_ms: UInt | None = None
    tokens_per_sec: float | None = Field(default=None, ge=0)


class ImageProgress(Strict):
    progress: float = Field(ge=0, le=1)
    step: UInt | None = None
    total_steps: UInt | None = None


class ImageCompleted(Strict):
    asset_id: Id
    mime: Literal["image/png", "image/jpeg"]
    width: Annotated[int, Field(ge=1, le=4096)]
    height: Annotated[int, Field(ge=1, le=4096)]


class SyncEvent(Strict):
    action: Literal["message_created", "delta", "completed", "cancelled", "conversation_deleted"]
    conversation_id: Id
    request_id: Id | None = None
    role: Literal["user", "assistant"] | None = None
    text: str | None = None
    seq: UInt | None = None
    model_id: str | None = Field(default=None, max_length=128)
    sender_device_id: Id | None = None
    asset_ids: list[Id] = Field(default_factory=list, max_length=4)


class Toast(Strict):
    message: str
    level: Literal["info", "warning"]


class Error(Strict):
    code: Id
    message: str
    retryable: bool
    related_id: Id | None = None


class Ping(Strict):
    nonce: Id


PAYLOADS = {
    "hello": Hello,
    "auth": Union[Auth, AuthOk],
    "state": State,
    "audio_start": AudioStart,
    "audio_end": AudioEnd,
    "transcript": Transcript,
    "assistant_text_delta": TextDelta,
    "interrupt": Interrupt,
    "tool_request": ToolRequest,
    "tool_result": ToolResult,
    "chat_submit": ChatSubmit,
    "models_list": ModelsList,
    "model_select": ModelSelect,
    "conversation_subscribe": ConversationSubscribe,
    "model_capabilities": ModelCapabilities,
    "turn_status": TurnStatus,
    "image_progress": ImageProgress,
    "image_completed": ImageCompleted,
    "sync_event": SyncEvent,
    "toast": Toast,
    "error": Error,
    "ping": Ping,
    "pong": Ping,
}

# Pydantic's tagged envelope union mirrors the sealed variants in eno_core.
_variants = []
for _type, _payload in PAYLOADS.items():
    _variants.append(create_model(
        "".join(x.title() for x in _type.split("_")) + "Message", __base__=Strict,
        v=(Literal[1], ...), type=(Literal[_type], ...), id=(Id, ...),
        session_id=(Id | None, None), turn_id=(Id | None, None), payload=(_payload, ...)))
ADAPTER = TypeAdapter(Annotated[Union[tuple(_variants)], Field(discriminator="type")])

TURN_TYPES = {
    "audio_start",
    "audio_end",
    "transcript",
    "assistant_text_delta",
    "interrupt",
    "tool_request",
    "tool_result",
    "chat_submit",
    "turn_status",
    "image_progress",
    "image_completed",
}
SERVER_ONLY = {
    "state",
    "transcript",
    "assistant_text_delta",
    "tool_request",
    "toast",
    "model_capabilities",
    "turn_status",
    "image_progress",
    "image_completed",
    "sync_event",
}
CLIENT_ONLY = {
    "tool_result",
    "chat_submit",
    "models_list",
    "model_select",
    "conversation_subscribe",
}

_INT_FIELDS = {
    "v",
    "stream_id",
    "seq",
    "final_seq",
    "channels",
    "frame_ms",
    "sample_rate_hz",
    "width",
    "height",
    "context_length",
    "estimated_ram_mb",
    "weights_mb",
    "queue_position",
    "message_id",
    "ttft_ms",
    "elapsed_ms",
    "step",
    "total_steps",
}
_BOOL_FIELDS = {
    "ack",
    "final",
    "retryable",
    "want_audio",
    "generate_image",
    "regenerate",
    "streaming",
    "audio_streaming",
    "vision",
    "image_generation",
    "available",
    "vision_available",
    "image_generation_available",
    "stt_available",
    "tts_available",
}


def parse_control(data: dict, direction: Literal["client", "server"]):
    # Python bool is an int subclass; forbid it for literal numeric fields too.
    def reject_bool_numbers(value):
        if isinstance(value, dict):
            for k, v in value.items():
                if k in _INT_FIELDS and v is not None and type(v) is not int:
                    raise ValueError("integer required")
                if k == "protocol_versions" and (not isinstance(v, list) or any(type(x) is not int for x in v)):
                    raise ValueError("integer protocol versions required")
                if k in _BOOL_FIELDS and v is not None and type(v) is not bool:
                    raise ValueError("boolean required")
                reject_bool_numbers(v)
        elif isinstance(value, list):
            for v in value:
                reject_bool_numbers(v)

    reject_bool_numbers(data)
    msg = ADAPTER.validate_python(data)
    typ, p = msg.type, msg.payload
    if typ in TURN_TYPES and not msg.turn_id:
        raise ValueError("turn_id required")
    if typ not in TURN_TYPES | {"state", "error"} and msg.turn_id is not None:
        raise ValueError("unexpected turn_id")
    if typ != "hello" and not (typ == "auth" and direction == "client") and not msg.session_id:
        raise ValueError("session_id required")
    if typ == "hello":
        if msg.session_id is not None or (direction == "server") != (p.platform == "macos") or (direction == "server") != (p.server_id is not None):
            raise ValueError("invalid hello direction")
    if typ == "auth":
        if (direction == "client") != isinstance(p, Auth) or (direction == "client" and msg.session_id is not None):
            raise ValueError("invalid auth direction")
        if isinstance(p, AuthOk) and msg.session_id != p.session_id:
            raise ValueError("session mismatch")
    if direction == "client" and typ in SERVER_ONLY or direction == "server" and typ in CLIENT_ONLY:
        raise ValueError("invalid direction")
    if typ == "audio_start" and (not isinstance(p, AudioStart) or p.sample_rate_hz != (16000 if direction == "client" else 24000)):
        raise ValueError("invalid audio rate")
    if typ == "interrupt" and (not isinstance(p, Interrupt) or (direction == "server") != (p.ack is True)):
        raise ValueError("invalid interrupt direction")
    return msg


HEADER = struct.Struct("!2sBBIII")


def parse_audio(data: bytes, direction: str):
    if not 16 <= len(data) <= 131072:
        raise ValueError("invalid binary length")
    magic, version, kind, stream, seq, size = HEADER.unpack_from(data)
    if magic != b"EN" or version != 1 or kind != (1 if direction == "client" else 2) or stream == 0 or size != len(data) - 16 or size % 2:
        raise ValueError("invalid audio header")
    return stream, seq, data[16:]


def pack_audio(stream_id: int, seq: int, pcm: bytes, direction: Literal["client", "server"] = "server") -> bytes:
    if stream_id <= 0 or seq < 0 or len(pcm) > 131056 or len(pcm) % 2:
        raise ValueError("invalid audio payload")
    kind = 1 if direction == "client" else 2
    return HEADER.pack(b"EN", 1, kind, stream_id, seq, len(pcm)) + pcm


def schema_document():
    return {"controls": ADAPTER.json_schema(), "tool_arguments": {k: v.model_json_schema() for k, v in TOOL_ARGS.items()}}
