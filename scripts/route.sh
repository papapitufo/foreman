#!/usr/bin/env bash
# Decide what a GitHub event means for foreman, and dispatch the stage that should run.
# Runs no model. Anything from someone not in allowed_authors is ignored.
source "$FOREMAN_HOME/scripts/lib.sh"

ev="$GITHUB_EVENT_NAME"
E="$GITHUB_EVENT_PATH"
j() { jq -r "$1 // empty" "$E"; }

if [ "$(j .sender.type)" = "Bot" ]; then echo "ignoring bot event"; exit 0; fi

if [ "$ev" = pull_request ]; then
  pr="$(j .pull_request.number)"; sender="$(j .sender.login)"
  [ "$(j .pull_request.head.repo.full_name)" = "$REPO" ] || { echo "PR from a fork"; exit 0; }
  case "$(j .pull_request.head.ref)" in foreman/issue-*) ;; *) echo "not a foreman PR"; exit 0 ;; esac
  case "$(j .action)" in
    labeled)
      # Re-adding "foreman" to a PR picks it back up: resolve conflicts, or review again.
      [ "$(j .label.name)" = foreman ] && is_allowed "$sender" && sync_or_review "$pr" || echo "label ignored" ;;
    closed)
      if [ "$(j .pull_request.merged)" = true ]; then
        set_state "$pr" foreman:merged
        sweep_conflicts "$pr"
      fi ;;
  esac
  exit 0
fi

num="$(j .issue.number)"
author="$(j .issue.user.login)"
is_pr=false; [ -n "$(j .issue.pull_request.url)" ] && is_pr=true
labels="$(jq -r '.issue.labels[]?.name' "$E")"
has() { printf '%s\n' "$labels" | grep -qxF "$1"; }
has_state() { for s in $STATE_LABELS; do has "$s" && return 0; done; return 1; }

if has foreman:stopped; then echo "#$num is stopped"; exit 0; fi

case "$ev" in
  issues)
    action="$(j .action)"; sender="$(j .sender.login)"
    $is_pr && exit 0
    case "$action" in
      opened)
        is_allowed "$author" || { echo "author $author not allowed"; exit 0; }
        if [ "$(cfg '.intake // "new"')" = "label" ] && ! has foreman; then echo "intake=label and no foreman label"; exit 0; fi
        dispatch triage "$num" ;;
      edited)
        is_allowed "$author" || exit 0
        has needs-info && dispatch triage "$num" || echo "edit ignored" ;;
      labeled)
        # An allowed person adding the "foreman" label vouches for the ticket, whoever wrote it.
        [ "$(j .label.name)" = "foreman" ] && is_allowed "$sender" && ! has_state && dispatch triage "$num" || echo "label ignored" ;;
    esac ;;

  issue_comment)
    [ "$(j .action)" = "created" ] || exit 0
    who="$(j .comment.user.login)"
    is_allowed "$who" || { echo "commenter $who not allowed"; exit 0; }
    body="$(j .comment.body)"
    first="$(printf '%s\n' "$body" | head -1)"
    cmd="$(printf '%s' "$first" | awk '{print $1}')"
    rest="$(printf '%s\n' "$body" | sed '1s/^[^ ]*[ ]*//')"
    case "$cmd" in
      /foreman)    if $is_pr; then sync_or_review "$num"; else dispatch triage "$num"; fi ;;
      /proceed)    $is_pr || dispatch plan "$num" 0 "The author chose to proceed without more detail. ${rest}" ;;
      /approve)    $is_pr || { has foreman:awaiting-approval && dispatch implement "$num" 0 "$rest" || echo "nothing awaiting approval"; } ;;
      /auto-merge) add_label "$num" auto-merge; printf 'Will merge on its own once the reviewer approves.' | comment "$num" ack ;;
      /stop)       set_state "$num" foreman:stopped; printf 'Stopped. Comment `/foreman` to start over.' | comment "$num" ack ;;
      /fix)        $is_pr && dispatch fix "$num" 0 "$rest" ;;
      /review)     $is_pr && dispatch review "$num" 1 ;;
      *)
        # The author answering foreman's questions: look at the ticket again.
        if ! $is_pr && has needs-info && [ "$who" = "$author" ]; then dispatch triage "$num"; else echo "plain comment, nothing to do"; fi ;;
    esac ;;

  *) echo "event $ev not handled" ;;
esac

exit 0
