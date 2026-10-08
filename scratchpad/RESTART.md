# Bringing the factory up and down

Written 2026-10-06. Three things run: the UI server, the two dispatchers, and a
tunnel. The agent loops are not daemons — the dispatchers start them.

P=/home/root-exp/multiagent
FACTORY_PROJECTS=/home/product/.factory/projects

## Up

    # task dispatcher — runs as delivery (worker + QA worker)
    sudo -u delivery bash -c "cd $P && FACTORY_PROJECTS=/home/product/.factory/projects \
      nohup ./scripts/dispatch.sh > /tmp/dispatch.log 2>&1 &"

    # spec dispatcher — runs as product (product + QA lead)
    sudo -u product bash -c "cd $P && FACTORY_PROJECTS=/home/product/.factory/projects \
      nohup ./scripts/dispatch-spec.sh > /tmp/dispatch-spec.log 2>&1 &"

    # UI, if it is not already up (check: curl -s localhost:8137 -o /dev/null -w '%{http_code}')
    sudo -u product bash -c "cd $P && nohup python3 -c \
      \"from pathlib import Path; from factory.api import serve; serve(Path('$P'))\" \
      > /tmp/ui.log 2>&1 &"

    # public URL for the UI
    nohup cloudflared tunnel --url http://localhost:8137 --no-autoupdate \
      > /tmp/cf-8137.log 2>&1 &
    sleep 12 && grep -o 'https://[a-z0-9-]*\.trycloudflare\.com' /tmp/cf-8137.log | head -1

## Down

    pkill -u delivery -f dispatch.sh
    pkill -u product  -f dispatch-spec.sh
    pkill -u delivery -f 'ralph.sh|qa.sh'       # any loop mid-flight
    pkill -u product  -f 'product.sh|qa-lead.sh'
    # leave the UI (product, python3 ... factory.api) up — it is read-only
    # leave cloudflared --url http://localhost:3000 ALONE: that is the user's
    # own next-server tunnel, not ours.

## Which model each role runs on

factory.conf, two knobs. Empty means "omit --model, use the account default".

    WORKER_MODEL   ralph.sh (tech worker), qa.sh (QA worker)
    LEAD_MODEL     product.sh, qa-lead.sh

The office reads these off disk per request, so changing factory.conf changes
the desk plates with no restart. Loops in flight keep the model they started
with; the next invocation picks up the change.

## Checking what is actually running

    ps -eo user,pid,etime,cmd | grep -E 'dispatch|ralph|qa\.sh|product\.sh|qa-lead|factory\.api|cloudflared' | grep -v grep

## Trap: the model knobs live in the PROJECT's factory.conf

Every loop resolves its root from `git rev-parse --git-common-dir` and sources
the conf it finds there. That is the *project's* factory.conf under
/home/product/.factory/projects/<name>/, not this repo's. Setting the knobs
here changes nothing for a running project. setup/scaffold.sh now emits them,
so new projects are covered; existing ones were filled in by hand.

Check every project at once:

    for d in /home/product/.factory/projects/*/; do
      printf "%-12s " "$(basename "$d")"
      sudo -u product grep -hE '^(WORKER|LEAD)_MODEL' "$d/factory.conf" | tr '\n' ' '; echo
    done

## NEVER sync factory.conf between projects

Every other machine file is byte-identical across projects by design — that is
what makes one oracle serve them all. factory.conf is the exception and the
whole point: it carries PROJECT_KEY and PROJECT_NAME.

Copying the factory's conf into rag-api overwrote its identity with
PROJECT_KEY="FAC" / PROJECT_NAME="Factory", so the board showed the project as
the factory and would have prefixed its issues FAC-. It also silently dropped
TRUNK, because the factory's conf did not have it yet.

Sync the scripts. Add conf KEYS one at a time, only when absent:

    for k in 'MAX_CRITERIA_PER_TASK=4' 'MERGE_BY="human"'; do
      key="${k%%=*}"
      grep -q "^$key=" "$proj/factory.conf" || printf '%s\n' "$k" >> "$proj/factory.conf"
    done

Check identity after any conf work:

    for p in /home/product/.factory/projects/*/; do
      printf '%-12s %s\n' "$(basename "$p")" \
        "$(grep -hE '^PROJECT_(KEY|NAME)=' "$p/factory.conf" | tr '\n' ' ')"
    done
