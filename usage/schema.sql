-- Everything that the counter keeps. `day` is the number of days since 1970-01-01 (UTC).

-- "On this day, n devices (or people) used Valerie whose last use was `gap` days before": 0 = never before, 30 = 30 or more.
-- who: mac | ios (devices) | people (devices that share a random ID count once).
CREATE TABLE IF NOT EXISTS counts (day INTEGER, who TEXT, gap INTEGER, n INTEGER, PRIMARY KEY (day, who, gap)) WITHOUT ROWID;

-- Only for those who opted in to an ID: the ID and the last day it was used. Forgotten after 31 days without use.
CREATE TABLE IF NOT EXISTS ids (id TEXT PRIMARY KEY, day INTEGER) WITHOUT ROWID;

-- When somebody typed a wrong login on the owner's page, for a day, so that five wrong ones lock it. Not who or from where.
CREATE TABLE IF NOT EXISTS tries (id INTEGER PRIMARY KEY, at INTEGER);

-- What GitHub says about downloads so far, once a day. Nothing here comes from people's devices.
CREATE TABLE IF NOT EXISTS downloads (day INTEGER, file TEXT, n INTEGER, PRIMARY KEY (day, file)) WITHOUT ROWID;
