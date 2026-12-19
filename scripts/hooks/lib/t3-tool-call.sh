# shellcheck shell=bash disable=SC2034
T3_KNOWN_TOOLS="ci_logs ci_rerun comment_on_issue create_issue create_threads delegate_task delete_scheduled_task device_close device_list device_open device_screenshot html_preview html_render link_issue link_pull_request link_pull_requests list_issues list_scheduled_tasks list_thread_issues list_thread_pull_requests orchestrator_capabilities preview_act preview_dialog preview_evaluate preview_navigate preview_open preview_recording_start preview_recording_stop preview_resize preview_set_appearance preview_snapshot preview_status preview_wait_for pull_request_create pull_request_list pull_request_merge pull_request_read pull_request_respond pull_request_review pull_request_update read_issue read_pull_request_guide request_secret run_scheduled_task_now schedule_task send_to_user set_issue_state t3_attachment_discard t3_attachment_prepare_upload t3_background_wait t3_environment_links t3_environment_preferences_update t3_environment_read t3_mcp_server_update t3_mcp_servers_read t3_pending_request t3_preview_close t3_preview_list t3_project_clone t3_project_create t3_project_delete t3_project_list t3_project_read t3_project_update t3_queue t3_submit_output t3_theme_read t3_theme_set t3_thread_configure t3_thread_interrupt t3_thread_launch t3_thread_list t3_thread_organize t3_thread_read t3_thread_search t3_thread_send t3_thread_send_attachments t3_thread_transfer t3_thread_update t3_thread_wait t3_workflow_stop t3_worktree_handoff t3_worktree_list t3_worktree_status task_cancel task_status unlink_issue unlink_pull_request unlink_pull_requests unwatch_pull_request watch_pull_request write_pull_request_guides"

t3_tool_call_unwrap() {
    local pfx="$1" inner new
    T3_WRAPPED=0
    [ "$tool" = "${pfx}tool_call" ] || return 0
    inner=$(jq -er '.tool_input | objects | .name | strings | select(test("\\A[a-z0-9_]+\\z"))' <<<"$input") || {
        T3_UNWRAP_WHY="Its tool_input is not {\"name\": <a T3 tool name>, \"arguments\": {...}}, so the call it wraps cannot be judged."
        return 2
    }
    case " $T3_KNOWN_TOOLS " in
        *" $inner "*) ;;
        *) T3_UNWRAP_WHY="The tool it wraps is not a known T3 tool, so it cannot be judged."; return 2 ;;
    esac
    new=$(jq -c --arg n "$pfx$inner" '
        .tool_input as $w
        | (if ($w | has("arguments")) and $w.arguments != null then $w.arguments else {} end) as $a
        | if ($a | type) != "object" or ($a | has("_wrapper")) then error("arguments is not a plain object") else . end
        | ($w | del(.name, .arguments)) as $rest
        | .tool_name = $n | .tool_input = (if ($rest | length) > 0 then $a + {_wrapper: $rest} else $a end)' <<<"$input" 2>/dev/null) || {
        T3_UNWRAP_WHY="Its arguments are not a JSON object, so the call it wraps cannot be judged."
        return 2
    }
    input="$new"
    tool="$pfx$inner"
    T3_WRAPPED=1
    return 0
}
