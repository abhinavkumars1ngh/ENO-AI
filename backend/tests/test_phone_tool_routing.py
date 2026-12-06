import asyncio
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest

from backend.mobile.gateway import LocalInferenceGateway


@pytest.mark.parametrize("capabilities, routed", [
    (["audio_pcm", "apple_health", "calendar_planner"], True),
    (["audio_pcm"], False),
])
def test_final_voice_transcript_has_one_dispatcher(capabilities, routed):
    gateway = SimpleNamespace(
        registry=SimpleNamespace(transcribe_pcm16=AsyncMock(return_value="Read my agenda"), _active_stt="fixture"),
        diagnostics=Mock(), _cancelled_turns=set(), current_life_state=lambda: {},
        submit_chat_turn=AsyncMock(),
    )
    session = SimpleNamespace(active_uplink_stream=1, active_uplink_turn="turn",
                              uplink_pcm=bytearray(640), session_id="session", device_id="device",
                              platform="ios", capabilities=capabilities,
                              active_conversation_id="conversation", send_json=AsyncMock())
    asyncio.run(LocalInferenceGateway.handle_audio_end(gateway, session, turn_id="turn", stream_id=1, reason="complete"))
    transcripts = [call.args[0] for call in session.send_json.await_args_list if call.args[0]["type"] == "transcript"]
    assert [m["payload"]["text"] for m in transcripts] == ["Read my agenda"]
    assert gateway.submit_chat_turn.await_count == (0 if routed else 1)
