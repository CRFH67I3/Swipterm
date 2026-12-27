retry() (
  local output errors code
  output=$(mktemp)
  errors=$(mktemp)
  trap 'rm -f "$output" "$errors"' EXIT
  until "$@" > "$output" 2> "$errors"; do
    code=$?
    cat "$errors" >&2
    # gh api reports an error response with an empty JSON body as "unexpected end of JSON input"
    # (gh 2.104.0, pkg/cmd/api/api.go:495-500, 657-671).
    grep -qE 'HTTP 5[0-9]{2}|unexpected end of JSON input|returned error: 5[0-9]{2}|Internal Server Error|fatal error in commit_refs|HTTP 404: Not Found \(https://uploads\.github\.com/' "$errors" || return "$code"
    sleep 10
  done
  cat "$output"
  cat "$errors" >&2
)

delete() {
  local errors
  errors=$(gh api -X DELETE "$1" 2>&1 > /dev/null) && return
  [[ "$errors" == *"HTTP 404"* ]] && return
  echo "$errors" >&2
  return 1
}

# gh release view and download report a failed draft lookup as "release not found" when the published
# lookup finds nothing (gh 2.104.0, pkg/cmd/release/shared/fetch.go:183-224), so look releases up with gh api.
drafts() {
  gh api "repos/$GITHUB_REPOSITORY/releases?per_page=100" --jq ".[] | select(.draft and .tag_name == \"$1\") | .url"
}

upload_asset() {
  local release=$1 file=$2 name=${2##*/} asset digest
  asset=$(gh api "$release/assets" --jq ".[] | select(.name == \"$name\")") || return
  digest=$(shasum -a 256 "$file") || return
  digest="sha256:${digest%% *}"
  if [ -n "$asset" ]; then
    if jq -e --arg digest "$digest" '.state == "uploaded" and .digest == $digest' <<< "$asset" > /dev/null; then
      echo "Already uploaded $name"
      return
    fi
    delete "$(jq -r .url <<< "$asset")" || return
  fi
  gh api "https://uploads.github.com/repos/$GITHUB_REPOSITORY/releases/${release##*/}/assets?name=$name" \
    -H 'Content-Type: application/octet-stream' --input "$file" | jq -e --arg digest "$digest" '.state == "uploaded" and .digest == $digest' > /dev/null || return
  echo "Uploaded $name"
}

upload_assets() {
  local release=$1 file pid failed=0
  local pids=()
  shift
  for file in "$@"; do
    retry upload_asset "$release" "$file" &
    pids+=("$!")
  done
  for pid in "${pids[@]}"; do
    wait "$pid" || failed=1
  done
  return "$failed"
}
