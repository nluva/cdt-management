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

def _load_token() -> str:
    """上报 token：环境变量优先，否则在数据目录里生成一次并记住。

    以前要求管理员自己 -e 一个环境变量，装面板和装 agent 都得手工对一遍，
    容易对错也容易忘。现在面板自己生成，agent 端用「生成安装命令」一键拿到。
    """
    env = os.environ.get("CDT_LOCAL_TRAFFIC_TOKEN", "").strip()
    if env:
        return env
    data_dir = os.environ.get("CDT_DATA_DIR", "/data")
    path = os.path.join(data_dir, "local_traffic.token")
    try:
        with open(path, "r", encoding="utf-8") as fh:
            token = fh.read().strip()
        if token:
            return token
    except OSError:
        pass
    token = os.urandom(24).hex()
    try:
        os.makedirs(data_dir, exist_ok=True)
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(token)
    except OSError:
        pass
    return token


TOKEN = _load_token()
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
