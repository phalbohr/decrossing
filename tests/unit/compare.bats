load '../helpers/common'

setup() {
  decrossing_setup
  load_lib compare
  FX=$REPO_ROOT/tests/fixtures/compare
  CFG=$(cat "$FX/config.json")
  USER_A=$(cat "$FX/user-service-1.json")
  FRONT_B=$(cat "$FX/frontend-1.json")
  ANALYTICS_C=$(cat "$FX/analytics-1.json")
  PATCH='user-service / endpoints / PATCH /api/v1/users/{}/roles'
  AGREED=$(jq -nc --arg r "$PATCH" '{resource: $r, owner: "user-service#1", consumer: "frontend#1", discussion: "user-service#1 / 8f3c2a1b9d", proposal_note_id: 2134567}')
  AGREED_C=$(jq -nc --arg r "$PATCH" '{resource: $r, owner: "user-service#1", consumer: "analytics#1", discussion: "user-service#1 / 1a2b3c4d5e", proposal_note_id: 2134568}')
  F_A='{"project_id":101,"iid":1}'
  F_B='{"project_id":102,"iid":1}'
}

with_agreed() {
  jq -c --argjson e "$2" '.agreed = [$e]' <<<"$1"
}

sha12() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum
  else
    shasum -a 256
  fi | cut -c1-12
}

@test "compare_normalize endpoints trims, collapses spaces, upper-cases the method and normalizes segments" {
  run compare_normalize endpoints '  patch   /api/v1/Users/{ID}/roles/ '
  [ "$status" -eq 0 ]
  [ "$output" = "PATCH /api/v1/users/{}/roles" ]
}

@test "compare_normalize endpoints maps :name segments and keeps the root path" {
  run compare_normalize endpoints 'get /admin/users/:id/'
  [ "$status" -eq 0 ]
  [ "$output" = "GET /admin/users/{}" ]
  run compare_normalize endpoints 'GET /'
  [ "$status" -eq 0 ]
  [ "$output" = "GET /" ]
}

@test "compare_normalize routes normalizes like an endpoint path" {
  run compare_normalize routes '/Admin/Users/:ID/badges/'
  [ "$status" -eq 0 ]
  [ "$output" = "/admin/users/{}/badges" ]
}

@test "compare_normalize tables removes the schema and keeps the bracket part" {
  run compare_normalize tables 'public.Item_Location(Storage_Bin)'
  [ "$status" -eq 0 ]
  [ "$output" = "item_location(storage_bin)" ]
}

@test "compare_normalize events and types only lower-case" {
  run compare_normalize events 'UserRoleChanged'
  [ "$status" -eq 0 ]
  [ "$output" = "userrolechanged" ]
  run compare_normalize types 'UserDTO'
  [ "$status" -eq 0 ]
  [ "$output" = "userdto" ]
}

@test "compare_normalize rejects empty text, unknown type and endpoint without method" {
  run compare_normalize endpoints '   '
  [ "$status" -eq 2 ]
  run compare_normalize widgets 'x'
  [ "$status" -eq 2 ]
  run compare_normalize endpoints '/api/v1/users'
  [ "$status" -eq 2 ]
}

@test "compare_resource_id builds service, type and normalized text" {
  run compare_resource_id user-service endpoints 'PATCH /api/v1/users/{id}/roles'
  [ "$status" -eq 0 ]
  [ "$output" = "$PATCH" ]
}

@test "compare_ids_overlap accepts equal ids and a name with its part, in both orders" {
  run compare_ids_overlap "$PATCH" "$PATCH"
  [ "$status" -eq 0 ]
  run compare_ids_overlap 'a / tables / item' 'a / tables / item(x)'
  [ "$status" -eq 0 ]
  run compare_ids_overlap 'a / tables / item(x)' 'a / tables / item'
  [ "$status" -eq 0 ]
}

@test "compare_ids_overlap rejects two different parts and two different names" {
  run compare_ids_overlap 'a / tables / item(x)' 'a / tables / item(y)'
  [ "$status" -eq 1 ]
  run compare_ids_overlap 'a / tables / item' 'a / tables / other'
  [ "$status" -eq 1 ]
}

@test "compare_broader returns the id without a part in both orders" {
  run compare_broader 'a / tables / item(x)' 'a / tables / item'
  [ "$output" = 'a / tables / item' ]
  run compare_broader 'a / tables / item' 'a / tables / item(x)'
  [ "$output" = 'a / tables / item' ]
  run compare_broader "$PATCH" "$PATCH"
  [ "$output" = "$PATCH" ]
}

@test "compare_early picks the earlier created_at" {
  run compare_early "$USER_A" "$FRONT_B"
  [ "$output" = a ]
  run compare_early "$FRONT_B" "$USER_A"
  [ "$output" = b ]
}

@test "compare_early on equal created_at picks the lower note id" {
  same_time_b=$(jq -c '.created_at = "2026-11-27T10:00:00.000Z"' <<<"$FRONT_B")
  run compare_early "$USER_A" "$same_time_b"
  [ "$output" = a ]
  run compare_early "$same_time_b" "$USER_A"
  [ "$output" = b ]
}

@test "compare_agreement succeeds when both sides hold the identical entry" {
  A=$(with_agreed "$USER_A" "$AGREED")
  B=$(with_agreed "$FRONT_B" "$AGREED")
  run compare_agreement "$A" "$B" "$PATCH"
  [ "$status" -eq 0 ]
}

@test "compare_agreement fails when one side lacks the entry" {
  A=$(with_agreed "$USER_A" "$AGREED")
  run compare_agreement "$A" "$FRONT_B" "$PATCH"
  [ "$status" -eq 1 ]
}

@test "compare_agreement fails when the entries differ or record another resource" {
  A=$(with_agreed "$USER_A" "$AGREED")
  other_note=$(jq -c '.proposal_note_id = 1' <<<"$AGREED")
  B=$(with_agreed "$FRONT_B" "$other_note")
  run compare_agreement "$A" "$B" "$PATCH"
  [ "$status" -eq 1 ]
  B=$(with_agreed "$FRONT_B" "$AGREED")
  run compare_agreement "$A" "$B" 'user-service / endpoints / GET /api/v1/users/{}'
  [ "$status" -eq 1 ]
}

@test "compare_pair: owns and uses without Agreement is an Overlap with both sides in entries" {
  run compare_pair "$USER_A" "$FRONT_B" "$CFG"
  [ "$status" -eq 0 ]
  jq -e '.overlap == true' <<<"$output"
  jq -e --arg r "$PATCH" '.resources == [$r]' <<<"$output"
  jq -e '.early == {"project_id":101,"iid":1} and .late == {"project_id":102,"iid":1}' <<<"$output"
  jq -e '.entries[0].a.relation == "owns" and .entries[0].b.relation == "uses"' <<<"$output"
  jq -e '.conflict_id | test("^conf-[0-9a-f]{12}$")' <<<"$output"
  jq -e '.blocked["101-1"] == ["user-service"] and .blocked["102-1"] == ["frontend"]' <<<"$output"
}

@test "compare_pair: owns and uses with Agreement is no Overlap" {
  A=$(with_agreed "$USER_A" "$AGREED")
  B=$(with_agreed "$FRONT_B" "$AGREED")
  run compare_pair "$A" "$B" "$CFG"
  [ "$status" -eq 0 ]
  jq -e '.overlap == false and .conflict_id == null and .resources == [] and .entries == []' <<<"$output"
  jq -e '.blocked["101-1"] == [] and .blocked["102-1"] == []' <<<"$output"
}

@test "compare_pair: owns and uses is no Overlap when owns_uses_conflict is false" {
  cfg=$(jq -c '.owns_uses_conflict = false' <<<"$CFG")
  run compare_pair "$USER_A" "$FRONT_B" "$cfg"
  jq -e '.overlap == false' <<<"$output"
}

@test "compare_pair: uses and uses is never an Overlap" {
  run compare_pair "$FRONT_B" "$ANALYTICS_C" "$CFG"
  jq -e '.overlap == false' <<<"$output"
}

@test "compare_pair: owns and owns is an Overlap even with Agreement" {
  billing=$(jq -c '.feature = {"project_id":104,"iid":1} | .ref = "billing#1" | .note_id = 2134530 | .created_at = "2026-11-27T10:00:03.000Z"' <<<"$USER_A")
  A=$(with_agreed "$USER_A" "$AGREED")
  B=$(with_agreed "$billing" "$AGREED")
  run compare_pair "$A" "$B" "$CFG"
  jq -e '.overlap == true' <<<"$output"
}

@test "compare_pair: a name and its part give the broader id as the contested resource" {
  owner=$(jq -nc '{feature:{project_id:101,iid:1}, ref:"user-service#1", note_id:1, created_at:"2026-11-27T10:00:00.000Z", status:"active", entries:[{id:"user-service / tables / users", service:"user-service", type:"tables", relation:"owns", used_by:null}], agreed:[]}')
  consumer=$(jq -nc '{feature:{project_id:102,iid:1}, ref:"frontend#1", note_id:2, created_at:"2026-11-27T10:00:01.000Z", status:"active", entries:[{id:"user-service / tables / users(storage_bin)", service:"user-service", type:"tables", relation:"uses", used_by:["frontend"]}], agreed:[]}')
  run compare_pair "$owner" "$consumer" "$CFG"
  jq -e '.resources == ["user-service / tables / users"]' <<<"$output"
  jq -e '.entries[0].resource == "user-service / tables / users" and .entries[0].a.id == "user-service / tables / users" and .entries[0].b.id == "user-service / tables / users(storage_bin)"' <<<"$output"
}

@test "compare_pair: an inactive record takes no part" {
  released=$(jq -c '.status = "released"' <<<"$FRONT_B")
  run compare_pair "$USER_A" "$released" "$CFG"
  jq -e '.overlap == false and .conflict_id == null' <<<"$output"
}

@test "compare_feature lists the Overlaps of one feature with every other active record" {
  records=$(jq -sc . "$FX/user-service-1.json" "$FX/frontend-1.json" "$FX/analytics-1.json")
  run compare_feature "$F_A" "$records" "$CFG"
  [ "$status" -eq 0 ]
  jq -e 'length == 2 and all(.overlap == true)' <<<"$output"
}

@test "AT-11 an Agreement of A and B that touches C gives a new pair A-C" {
  A=$(with_agreed "$USER_A" "$AGREED")
  B=$(with_agreed "$FRONT_B" "$AGREED")
  records=$(printf '%s\n%s\n%s\n' "$A" "$B" "$ANALYTICS_C" | jq -sc .)
  run compare_feature "$F_A" "$records" "$CFG"
  jq -e 'length == 1 and .[0].late == {"project_id":103,"iid":1}' <<<"$output"
  run compare_feature "$F_B" "$records" "$CFG"
  jq -e 'length == 0' <<<"$output"
}

@test "AT-26 owner with two Agreements on one resource: each pair matches only its own" {
  A=$(jq -c --argjson b "$AGREED" --argjson c "$AGREED_C" '.agreed = [$b, $c]' <<<"$USER_A")
  B=$(with_agreed "$FRONT_B" "$AGREED")
  C_wrong=$(with_agreed "$ANALYTICS_C" "$AGREED")
  run compare_pair "$A" "$B" "$CFG"
  jq -e '.overlap == false' <<<"$output"
  run compare_pair "$A" "$C_wrong" "$CFG"
  jq -e '.overlap == true' <<<"$output"
  C_own=$(with_agreed "$ANALYTICS_C" "$AGREED_C")
  run compare_pair "$A" "$C_own" "$CFG"
  jq -e '.overlap == false' <<<"$output"
}

@test "compare_conflict_id is symmetric, has the conf- format and hashes the sorted keys and resources" {
  run compare_conflict_id "$F_A" "$F_B" "[\"$PATCH\"]"
  [ "$status" -eq 0 ]
  [[ $output =~ ^conf-[0-9a-f]{12}$ ]]
  id_ab=$output
  run compare_conflict_id "$F_B" "$F_A" "[\"$PATCH\"]"
  [ "$output" = "$id_ab" ]
  expected="conf-$(printf '%s\n%s' '101-1,102-1' "$PATCH" | sha12)"
  [ "$id_ab" = "$expected" ]
}

@test "compare_conflict_id ignores the order of resources and changes with the resource set" {
  run compare_conflict_id "$F_A" "$F_B" '["b / x / 1","a / x / 2"]'
  id_ab=$output
  run compare_conflict_id "$F_A" "$F_B" '["a / x / 2","b / x / 1"]'
  [ "$output" = "$id_ab" ]
  run compare_conflict_id "$F_A" "$F_B" "[\"$PATCH\",\"a / x / 2\"]"
  [ "$output" != "$id_ab" ]
}

@test "AT-06 foreign API conflict blocks used_by repository" {
  run compare_blocked_services "$FRONT_B" "[\"$PATCH\"]" "$CFG"
  [ "$status" -eq 0 ]
  jq -e '. == ["frontend"]' <<<"$output"
}

@test "compare_blocked_services gives the owner service for an owns entry" {
  run compare_blocked_services "$USER_A" "[\"$PATCH\"]" "$CFG"
  jq -e '. == ["user-service"]' <<<"$output"
}

@test "compare_blocked_services gives every service for a uses entry without used_by" {
  no_used_by=$(jq -c '.entries[0].used_by = null' <<<"$FRONT_B")
  run compare_blocked_services "$no_used_by" "[\"$PATCH\"]" "$CFG"
  jq -e '. == ["*"]' <<<"$output"
}

@test "compare_blocked_services gives every service in block_mode session" {
  cfg=$(jq -c '.block_mode = "session"' <<<"$CFG")
  run compare_blocked_services "$FRONT_B" "[\"$PATCH\"]" "$cfg"
  jq -e '. == ["*"]' <<<"$output"
}

@test "compare_blocked_services gives an empty list without contested resources" {
  run compare_blocked_services "$FRONT_B" "[]" "$CFG"
  jq -e '. == []' <<<"$output"
}
