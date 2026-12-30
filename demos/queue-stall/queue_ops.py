"""Copy-on-claim queue used by the demonstration, not a general Redis queue."""
import json


def claim(redis):
    """Keep pending intact if the in-flight write cannot be admitted.

    WATCH and MULTI/EXEC prevent another worker from claiming the same head.
    An OOM while queueing HSET aborts before EXEC; no pending item is removed.
    """
    redis('WATCH', 'pending')
    payload = redis('LINDEX', 'pending', 0)
    if payload is None:
        redis('UNWATCH')
        return None
    job_id = json.loads(payload)['id']
    redis('MULTI')
    try:
        redis('HSET', 'inflight', job_id, payload)
        redis('LPOP', 'pending')
    except Exception:
        redis('DISCARD')
        raise
    result = redis('EXEC')
    if result is None:
        raise RuntimeError('Concurrent claim: retry the transaction')
    return job_id
