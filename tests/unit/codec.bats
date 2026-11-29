load '../helpers/common'

setup() {
  decrossing_setup
  load_lib
}

@test "codec_yaml_to_json converts a YAML object to compact JSON" {
  run bash -c 'source "$1"; printf "a: 1\nb: [x, y]\n" | codec_yaml_to_json' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 0 ]
  [ "$output" = '{"a":1,"b":["x","y"]}' ]
}

@test "codec_yaml_to_json rejects YAML aliases" {
  run bash -c 'source "$1"; printf "a: &x 1\nb: *x\n" | codec_yaml_to_json' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 2 ]
}

@test "codec_yaml_to_json rejects a non-object root" {
  run bash -c 'source "$1"; printf "[1, 2]\n" | codec_yaml_to_json' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 2 ]
}

@test "codec_yaml_to_json rejects empty input" {
  run bash -c 'source "$1"; printf "" | codec_yaml_to_json' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 2 ]
}

@test "codec_yaml_to_json rejects a parse error" {
  run bash -c 'source "$1"; printf "a: [\n" | codec_yaml_to_json' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 2 ]
}

@test "codec_json_to_yaml converts JSON to block YAML" {
  run bash -c 'source "$1"; printf "{\"a\":\"x\",\"b\":1}" | codec_json_to_yaml' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 0 ]
  [ "$output" = $'a: x\nb: 1' ]
}

@test "codec_note_build writes the marker line and a fenced YAML block" {
  run bash -c 'source "$1"; printf "{\"schema_version\":1,\"status\":\"active\"}" | codec_note_build intent' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "<!-- intent -->" ]
  [ "${lines[1]}" = '```yaml' ]
  [ "${lines[-1]}" = '```' ]
}

@test "codec_note_build keeps round=N on proposal" {
  run bash -c 'source "$1"; printf "{\"x\":1}" | codec_note_build "decross:proposal round=2"' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "<!-- decross:proposal round=2 -->" ]
}

@test "codec_note_build rejects a proposal without round" {
  run bash -c 'source "$1"; printf "{\"x\":1}" | codec_note_build decross:proposal' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 2 ]
}

@test "codec_note_build rejects round on a marker that has none" {
  run bash -c 'source "$1"; printf "{\"x\":1}" | codec_note_build "decross:notify round=1"' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 2 ]
}

@test "codec_note_build rejects an unknown marker" {
  run bash -c 'source "$1"; printf "{\"x\":1}" | codec_note_build decross:unknown' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 2 ]
}

@test "codec_note_parse reads a built note back into its document" {
  run bash -c 'source "$1"; printf "{\"x\":1}" | codec_note_build "decross:proposal round=1" | codec_note_parse 16384' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 0 ]
  [ "$output" = '{"ok":true,"marker":"decross:proposal","round":1,"doc":{"x":1}}' ]
}

@test "codec_note_parse accepts a body without the fence lines" {
  run bash -c 'source "$1"; printf "<!-- decross:notify -->\nfoo: bar\n" | codec_note_parse 16384' _ "$REPO_ROOT/lib/codec.sh"
  [ "$output" = '{"ok":true,"marker":"decross:notify","doc":{"foo":"bar"}}' ]
}

@test "codec_note_parse reports a body without a decrossing marker as not_decross" {
  run bash -c 'source "$1"; printf "Just a comment\n" | codec_note_parse 16384' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 0 ]
  [ "$output" = '{"ok":false,"marker":null,"error":"not_decross"}' ]
}

@test "codec_note_parse reports a marker with the wrong round rule as invalid_schema with the marker" {
  run bash -c 'source "$1"; printf "<!-- decross:proposal -->\n" | codec_note_parse 16384' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 0 ]
  [ "$output" = '{"ok":false,"marker":"decross:proposal","error":"invalid_schema"}' ]
}

@test "codec_note_parse refuses a body larger than the limit before parsing" {
  run bash -c 'source "$1"; printf "<!-- intent -->\nk: %s\n" "$(head -c 200 /dev/zero | tr "\0" a)" | codec_note_parse 64' _ "$REPO_ROOT/lib/codec.sh"
  [ "$status" -eq 0 ]
  [ "$output" = '{"ok":false,"marker":"intent","error":"too_large"}' ]
}

@test "codec_note_parse reports invalid YAML with the marker" {
  run bash -c 'source "$1"; printf "<!-- intent -->\n\`\`\`yaml\na: [\n\`\`\`\n" | codec_note_parse 16384' _ "$REPO_ROOT/lib/codec.sh"
  [ "$output" = '{"ok":false,"marker":"intent","error":"invalid_yaml"}' ]
}

@test "every test-task intent fixture is valid YAML with a single object root" {
  local file
  for file in "$REPO_ROOT"/tests/fixtures/intents/*.yaml; do
    run bash -c 'source "$1"; codec_yaml_to_json < "$2"' _ "$REPO_ROOT/lib/codec.sh" "$file"
    [ "$status" -eq 0 ]
  done
}

@test "every test-task intent fixture round-trips through a intent note" {
  local file body
  for file in "$REPO_ROOT"/tests/fixtures/intents/*.yaml; do
    body=$(bash -c 'source "$1"; codec_yaml_to_json < "$2" | codec_note_build intent' _ "$REPO_ROOT/lib/codec.sh" "$file")
    run bash -c 'source "$1"; codec_note_parse 65536 <<<"$2"' _ "$REPO_ROOT/lib/codec.sh" "$body"
    [[ $output == '{"ok":true,"marker":"intent","doc":'* ]]
  done
}
