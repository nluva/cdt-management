"""本机 agent 上报的流量读数（vnstat 月度上下行字节）。

阿里云 CDT 接口是账号级合计、而且滞后以小时计；对个别需要踩边的机器，改由本机
agent 每分钟上报，面板用这份数做阈值判断与保活，延迟降到分钟级。

上报里带上下行两个数，按服务器自己的计费口径算：
  max = 上行、下行取大（CDT 侧按方向计费时常用）
  sum = 上下行相加

读不到 / 过期返回 None，绝不返回 0.0 —— 0 意味着「没跑流量、不用停机」。
"""

from __future__ import annotations

import os
import time
from typing import Optional

from . import db

TOKEN = os.environ.get("CDT_LOCAL_TRAFFIC_TOKEN", "").strip()
FRESH_SECONDS = max(120, int(os.environ.get("CDT_LOCAL_TRAFFIC_FRESH", "1800")))


def current_month(now: Optional[float] = None) -> str:
    return time.strftime("%Y-%m", time.localtime(now))


def upsert(
    instance_id: str,
    month: str,
    *,
    rx: int = 0,
    tx: int = 0,
    nbytes: Optional[int] = None,
    now: Optional[float] = None,
) -> None:
    rx = max(0, int(rx or 0))
    tx = max(0, int(tx or 0))
    if nbytes is None:
        nbytes = max(rx, tx)
    nbytes = max(0, int(nbytes))
    ts = int(now if now is not None else time.time())
    db.execute(
        "INSERT INTO local_traffic(instance_id, month, rx, tx, bytes, updated_at) "
        "VALUES(?,?,?,?,?,?) ON CONFLICT(instance_id, month) DO UPDATE SET "
        "rx=excluded.rx, tx=excluded.tx, bytes=excluded.bytes, updated_at=excluded.updated_at",
        (instance_id, month, rx, tx, nbytes, ts),
    )


def get(
    instance_id: str, month: str, calc: str = "max", now: Optional[float] = None
) -> Optional[int]:
    """该实例本月的计费用量（字节）；没有记录或已过期返回 None。"""
    row = db.query_one(
        "SELECT rx, tx, bytes, updated_at FROM local_traffic WHERE instance_id=? AND month=?",
        (instance_id, month),
    )
    if row is None:
        return None
    ts = int(now if now is not None else time.time())
    if ts - int(row["updated_at"] or 0) > FRESH_SECONDS:
        return None
    rx = int(row["rx"] or 0)
    tx = int(row["tx"] or 0)
    if rx == 0 and tx == 0:
        return int(row["bytes"] or 0)  # 老 agent 只报 bytes
    return tx + rx if str(calc).lower() == "sum" else max(tx, rx)
