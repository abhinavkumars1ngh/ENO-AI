import json
from pathlib import Path
import pytest
from backend.mobile.protocol import parse_audio, parse_control, schema_document

ROOT = Path(__file__).resolve().parents[2] / 'docs/fixtures/device-v1'
MANIFEST = json.loads((ROOT / 'manifest.json').read_text())


@pytest.mark.parametrize('fixture', MANIFEST['controls'], ids=lambda f: f['path'])
def test_shared_control_contract(fixture):
    data = json.loads((ROOT / fixture['path']).read_text())
    if fixture['valid']:
        msg = parse_control(data, fixture['direction'])
        assert msg.model_dump(exclude_none=True) == data
    else:
        with pytest.raises(ValueError):
            parse_control(data, fixture['direction'])


@pytest.mark.parametrize('fixture', MANIFEST['binary'])
def test_shared_binary_contract(fixture):
    if fixture['valid']:
        assert len(parse_audio(bytes.fromhex(fixture['hex']), fixture['direction'])[2]) == 2
    else:
        with pytest.raises(ValueError):
            parse_audio(bytes.fromhex(fixture['hex']), fixture['direction'])


def test_generated_schema_is_current():
    assert json.loads((ROOT / 'schema.json').read_text()) == schema_document()
    generated = Path(__file__).resolve().parents[2] / 'packages/eno_core/lib/src/schema.g.dart'
    assert json.dumps(schema_document(), separators=(',', ':')) in generated.read_text()
