load '../helpers/common'

setup() {
  decrossing_setup
  load_lib compare intent
  FX=$REPO_ROOT/tests/fixtures/intent
  CFG=$(cat "$FX/config.json")
  DOC=$(cat "$FX/doc-valid.json")
  NOTE=$(cat "$FX/note.json")
  FEATURE='{"project_id":102,"iid":1}'
}

@test "intent_validate accepts a valid active document" {
  run intent_validate "$DOC" "$CFG"
  [ "$status" -eq 0 ]
}

@test "intent_validate accepts a released document with empty services" {
  run intent_validate "$(cat "$FX/doc-released.json")" "$CFG"
  [ "$status" -eq 0 ]
}

@test "AT-31 intent_validate rejects schema_version 2 as unknown_schema" {
  run intent_validate "$(cat "$FX/doc-v2.json")" "$CFG"
  [ "$status" -eq 2 ]
  [ "$output" = "unknown_schema" ]
}

@test "intent_validate rejects an unknown top-level field as invalid_schema" {
  run intent_validate "$(cat "$FX/doc-extra.json")" "$CFG"
  [ "$status" -eq 2 ]
  [ "$output" = "invalid_schema" ]
}

@test "intent_validate rejects an empty services map when the status is active" {
  run intent_validate "$(cat "$FX/services-empty-active.json")" "$CFG"
  [ "$status" -eq 2 ]
  [ "$output" = "invalid_schema" ]
}

@test "intent_validate rejects a bad status, a branch outside the pattern and a missing branch" {
  run intent_validate "$(jq '.status = "closed"' <<<"$DOC")" "$CFG"
  [ "$status" -eq 2 ]
  run intent_validate "$(jq '.branch = "role-badges"' <<<"$DOC")" "$CFG"
  [ "$status" -eq 2 ]
  run intent_validate "$(jq 'del(.branch)' <<<"$DOC")" "$CFG"
  [ "$status" -eq 2 ]
}

@test "intent_validate rejects a resource type outside the five types" {
  run intent_validate "$(jq '.services.frontend.cache = {"owns": ["x"]}' <<<"$DOC")" "$CFG"
  [ "$status" -eq 2 ]
  [ "$output" = "invalid_schema" ]
}

@test "intent_validate rejects a type with no owns or uses key" {
  run intent_validate "$(jq '.services.frontend.routes = {}' <<<"$DOC")" "$CFG"
  [ "$status" -eq 2 ]
  run intent_validate "$(jq '.services.frontend.routes = {"after": ["x"]}' <<<"$DOC")" "$CFG"
  [ "$status" -eq 2 ]
}

@test "intent_validate rejects a uses entry without resource and an agreed entry with a missing field" {
  run intent_validate "$(jq '.services.frontend.routes = {"uses": [{"used_by": ["x"]}]}' <<<"$DOC")" "$CFG"
  [ "$status" -eq 2 ]
  run intent_validate "$(jq 'del(.agreed) | .agreed = [{"resource": "r", "owner": "a#1", "consumer": "b#1", "discussion": "d"}]' <<<"$DOC")" "$CFG"
  [ "$status" -eq 2 ]
}

@test "intent_record normalizes resource ids with service keys and sets the note fields" {
  run intent_record "$FEATURE" frontend#1 "$NOTE" "$DOC" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.ref' <<<"$output")" = frontend#1 ]
  [ "$(jq -r '.issue_state' <<<"$output")" = opened ]
  [ "$(jq -r '.note_id' <<<"$output")" = 2134510 ]
  [ "$(jq -r '.author.username' <<<"$output")" = dev-a ]
  [ "$(jq -r '.status' <<<"$output")" = active ]
  [ "$(jq -r '.branch' <<<"$output")" = 1-role-badges ]
  [ "$(jq -r '.entries[0].id' <<<"$output")" = 'user-service / endpoints / PATCH /api/v1/users/{}/roles' ]
  [ "$(jq -r '.entries[0].relation' <<<"$output")" = owns ]
  [ "$(jq -r '.entries[1].used_by[0]' <<<"$output")" = frontend ]
  [ "$(jq -r '.entries[2].id' <<<"$output")" = 'frontend / routes / /admin/users/{}/badges' ]
  [ "$(jq -r '.entries[2].used_by' <<<"$output")" = null ]
  [ "$(jq -r '.doc.services | keys | length' <<<"$output")" = 2 ]
}

@test "intent_record keeps only the types of resource_types" {
  run intent_record "$FEATURE" frontend#1 "$NOTE" "$DOC" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(jq '[.entries[] | select(.type == "types")] | length' <<<"$output")" = 0 ]
  [ "$(jq '.entries | length' <<<"$output")" = 3 ]
}

@test "intent_record passes agreed entries through and defaults agreed to an empty list" {
  run intent_record "$FEATURE" frontend#1 "$NOTE" "$DOC" "$CFG"
  [ "$(jq -c '.agreed' <<<"$output")" = '[]' ]
  DOC_AGREED=$(cat "$FX/doc-agreed.json")
  run intent_record "$FEATURE" frontend#1 "$NOTE" "$DOC_AGREED" "$CFG"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.agreed[0].proposal_note_id' <<<"$output")" = 2134567 ]
}

@test "intent_record rejects a document that does not validate" {
  run intent_record "$FEATURE" frontend#1 "$NOTE" "$(cat "$FX/doc-v2.json")" "$CFG"
  [ "$status" -eq 2 ]
}

@test "intent_find_active returns the one active record, 1 for none and 6 for two active" {
  ONE='[{"status":"active","branch":"1-a"},{"status":"released","branch":"1-b"}]'
  run intent_find_active "$ONE"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.branch' <<<"$output")" = 1-a ]
  run intent_find_active '[{"status": "released"}]'
  [ "$status" -eq 1 ]
  run intent_find_active '[{"status": "active"}, {"status": "active"}]'
  [ "$status" -eq 6 ]
}

@test "intent_by_branch returns the active records of one branch" {
  RECS='[{"status":"active","branch":"1-a"},{"status":"active","branch":"2-b"},{"status":"released","branch":"1-a"},{"status":"active","branch":"1-a"}]'
  run intent_by_branch "$RECS" 1-a
  [ "$status" -eq 0 ]
  [ "$(jq 'length' <<<"$output")" = 2 ]
}

@test "intent_build creates an active version 1 document with empty agreed by default" {
  run intent_build '{"services":{"frontend":{"routes":{"owns":["/x"]}}}}' 1-role-badges
  [ "$status" -eq 0 ]
  [ "$(jq -c '.' <<<"$output")" = '{"schema_version":1,"status":"active","branch":"1-role-badges","services":{"frontend":{"routes":{"owns":["/x"]}}},"agreed":[]}' ]
}

@test "intent_build rejects an empty services map" {
  run intent_build '{"services":{}}' 1-role-badges
  [ "$status" -eq 2 ]
}

@test "intent_release_doc sets the status to released" {
  run intent_release_doc "$DOC"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' <<<"$output")" = released ]
  [ "$(jq -r '.services | keys | length' <<<"$output")" = 2 ]
}

@test "intent_ops_for returns the operations of one feature or an empty object" {
  CH='[{"feature":"frontend#1","add_owns":["r1"]},{"feature":"user-service#1","remove_owns":["r2"]}]'
  run intent_ops_for "$CH" frontend#1
  [ "$output" = '{"feature":"frontend#1","add_owns":["r1"]}' ]
  run intent_ops_for "$CH" analytics#1
  [ "$output" = '{}' ]
}

ops_record() {
  intent_record "$FEATURE" frontend#1 "$NOTE" "$1" "$CFG"
}

op_status() {
  intent_ops_status "$REC" "$1" 'user-service#1 / 8f3c2a1b9d' 2134567 | jq -c '[.[] | .status]'
}

@test "intent_ops_status gives done, apply and conflict for remove_owns" {
  REC=$(ops_record "$DOC")
  [ "$(op_status '{"remove_owns":["frontend / routes / /admin/users/{}/badges"]}')" = '["apply"]' ]
  [ "$(op_status '{"remove_owns":["frontend / routes / /other"]}')" = '["done"]' ]
  [ "$(op_status '{"remove_owns":["frontend / routes / /admin/users/{}"]}')" = '["done"]' ]
}

@test "intent_ops_status reports conflict when an entry of the relation overlaps the removed table" {
  DOC_TABLES=$(jq '.services.db = {"tables": {"owns": ["users(id, name)"]}}' <<<"$DOC")
  REC=$(ops_record "$DOC_TABLES")
  [ "$(op_status '{"remove_owns":["db / tables / users"]}')" = '["conflict"]' ]
  [ "$(op_status '{"remove_owns":["db / tables / users(id, name)"]}')" = '["apply"]' ]
}

@test "intent_ops_status gives done, apply and conflict for add_owns" {
  REC=$(ops_record "$DOC")
  [ "$(op_status '{"add_owns":["frontend / routes / /new"]}')" = '["apply"]' ]
  [ "$(op_status '{"add_owns":["frontend / routes / /admin/users/{}/badges"]}')" = '["done"]' ]
  [ "$(op_status '{"add_owns":["user-service / endpoints / GET /api/v1/users/{}"]}')" = '["conflict"]' ]
}

@test "intent_ops_status gives done, apply and conflict for add_uses with used_by" {
  REC=$(ops_record "$DOC")
  [ "$(op_status '{"add_uses":[{"resource":"user-service / endpoints / PATCH /api/v1/users/{}/roles","used_by":["frontend"]}]}')" = '["conflict"]' ]
  [ "$(op_status '{"add_uses":[{"resource":"user-service / endpoints / GET /api/v1/users/{}","used_by":["frontend"]}]}')" = '["done"]' ]
  [ "$(op_status '{"add_uses":[{"resource":"user-service / endpoints / GET /api/v1/users/{}","used_by":["analytics"]}]}')" = '["conflict"]' ]
  [ "$(op_status '{"add_uses":[{"resource":"user-service / endpoints / DELETE /api/v1/users/{}"}]}')" = '["apply"]' ]
}

@test "intent_ops_status gives done, apply and conflict for add_agreed" {
  REC=$(ops_record "$DOC")
  AGREED_OP='{"add_agreed":[{"resource":"user-service / endpoints / PATCH /api/v1/users/{}/roles","owner":"user-service#1","consumer":"frontend#1"}]}'
  [ "$(op_status "$AGREED_OP")" = '["apply"]' ]
  REC=$(ops_record "$(cat "$FX/doc-agreed.json")")
  [ "$(op_status "$AGREED_OP")" = '["done"]' ]
  REC=$(ops_record "$(jq '.agreed[0].discussion = "user-service#1 / other"' "$FX/doc-agreed.json")")
  [ "$(op_status "$AGREED_OP")" = '["conflict"]' ]
}

@test "AT-36 intent_ops_status reports conflict for an agreed entry of another discussion on remove" {
  REC=$(ops_record "$(jq '.agreed = [{"resource":"frontend / routes / /x","owner":"frontend#1","consumer":"user-service#1","discussion":"frontend#1 / other","proposal_note_id":1}]' <<<"$DOC")")
  [ "$(op_status '{"remove_owns":["frontend / routes / /x"]}')" = '["conflict"]' ]
}

@test "AT-36 intent_ops_status reports conflict when a present entry is agreed by another discussion on remove" {
  REC=$(ops_record "$(jq '.agreed = [{"resource":"frontend / routes / /admin/users/{}/badges","owner":"frontend#1","consumer":"user-service#1","discussion":"frontend#1 / other","proposal_note_id":1}]' <<<"$DOC")")
  [ "$(op_status '{"remove_owns":["frontend / routes / /admin/users/{}/badges"]}')" = '["conflict"]' ]
}

@test "intent_ops_status sees entries of the types resource type" {
  REC=$(ops_record "$DOC")
  [ "$(op_status '{"remove_owns":["frontend / types / badgerole"]}')" = '["apply"]' ]
}

@test "intent_ops_status is empty for a null or released record" {
  REC=null
  [ "$(op_status '{"add_owns":["frontend / routes / /new"]}')" = '[]' ]
  REC=$(ops_record "$(cat "$FX/doc-released.json")")
  [ "$(op_status '{"add_owns":["frontend / routes / /new"]}')" = '[]' ]
}

@test "intent_ops_apply applies the apply operations and writes normalized texts" {
  OPS='{"remove_owns":["frontend / routes / /admin/users/{}/badges"],"add_owns":["frontend / routes / /new/{}"],"add_uses":[{"resource":"user-service / endpoints / DELETE /api/v1/users/{}","used_by":["frontend"]}],"add_agreed":[{"resource":"user-service / endpoints / PATCH /api/v1/users/{}/roles","owner":"user-service#1","consumer":"frontend#1"}]}'
  run intent_ops_apply "$DOC" "$OPS" 'user-service#1 / 8f3c2a1b9d' 2134567
  [ "$status" -eq 0 ]
  [ "$(jq -c '.services.frontend.routes' <<<"$output")" = '{"owns":["/new/{}"]}' ]
  [ "$(jq -c '.services["user-service"].endpoints.uses' <<<"$output")" = '[{"resource":"GET /api/v1/users/{id}","used_by":["frontend"]},{"resource":"DELETE /api/v1/users/{}","used_by":["frontend"]}]' ]
  [ "$(jq -c '.agreed' <<<"$output")" = '[{"resource":"user-service / endpoints / PATCH /api/v1/users/{}/roles","owner":"user-service#1","consumer":"frontend#1","discussion":"user-service#1 / 8f3c2a1b9d","proposal_note_id":2134567}]' ]
}

@test "intent_ops_apply returns 3 and no document when any operation conflicts" {
  OPS='{"add_owns":["frontend / routes / /new"],"add_uses":[{"resource":"user-service / endpoints / PATCH /api/v1/users/{}/roles"}]}'
  run intent_ops_apply "$DOC" "$OPS" 'user-service#1 / 8f3c2a1b9d' 2134567
  [ "$status" -eq 3 ]
  [ -z "$output" ]
}
