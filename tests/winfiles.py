#!/usr/bin/env python3
"""modules/winfiles on crafted Windows files: hosts, services, protocol, boot.ini, a scheduled task and an answer
file, in the encodings Windows uses (UTF-16 either way, UTF-8 with a mark, Latin-1); passwords are left out unless asked
for; wrong or missing files give errors that name the file. Usage: winfiles.py [path of dksh]"""
import json, os, shutil, subprocess, sys, tempfile
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DKSH = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(root, "zig-out/usr/bin/dksh")
MODULE = os.path.join(root, "modules/winfiles/winfiles")
failed = []; checks = 0
def check(name, ok, got=None):
    global checks
    checks += 1
    if not ok:
        failed.append(name); print("FAIL", name, "" if got is None else repr(got)[:400])
work = tempfile.mkdtemp()
def put(name, data):
    p = os.path.join(work, name); open(p, "wb").write(data if isinstance(data, bytes) else data.encode()); return p
def js(expr):
    s = os.path.join(work, "run.dksh")
    open(s, "w").write('import "%s" as winfiles\nprint(json.stringify(%s))\n' % (MODULE, expr))
    r = subprocess.run([DKSH, s], capture_output=True, text=True, timeout=60)
    if r.returncode != 0: print("RUNERR", expr[:60], r.stderr[:500])
    return json.loads(r.stdout) if r.returncode == 0 else "ERROR " + r.stderr

hosts = "# Copyright\r\n\r\n127.0.0.1       localhost\r\n::1             localhost ip6-localhost  # loopback\r\n10.0.0.5\tserver1 srv1\tserver.example.com\r\n"
h = js('winfiles.hosts("%s")' % put("hosts", hosts))
check("hosts: addresses, names, comment", h == [{"address": "127.0.0.1", "names": ["localhost"], "comment": None},
    {"address": "::1", "names": ["localhost", "ip6-localhost"], "comment": "loopback"}, {"address": "10.0.0.5", "names": ["server1", "srv1", "server.example.com"], "comment": None}], h)
check("hosts in UTF-8 with a mark", js('winfiles.hosts("%s")' % put("hosts8", b"\xef\xbb\xbf" + "10.1.1.1 häst\n".encode()))[0]["names"] == ["häst"])
check("hosts in UTF-16 little endian", js('winfiles.hosts("%s")' % put("hosts16", b"\xff\xfe" + "10.1.1.1 häst ☃\r\n".encode("utf-16-le")))[0]["names"] == ["häst", "☃"])
check("hosts in UTF-16 big endian", js('winfiles.hosts("%s")' % put("hosts16b", b"\xfe\xff" + "10.1.1.1 häst\r\n".encode("utf-16-be")))[0]["names"] == ["häst"])
check("hosts in Latin-1 (not UTF-8)", js('winfiles.hosts("%s")' % put("hostsl", b"10.1.1.1 h\xe4st\n"))[0]["names"] == ["häst"])
check("read gives the decoded text", js('winfiles.read("%s")' % put("t16", b"\xff\xfe" + "a\u2603b".encode("utf-16-le"))) == "a☃b")
svc = js('winfiles.services("%s")' % put("services", "# c\r\necho 7/tcp\r\ndaytime 13/udp  # Daytime\r\nftp 21/tcp fil-transfer ftpd\r\nbroken line\r\nx abc/tcp\r\n"))
check("services: port, protocol, aliases, comment; broken lines skipped", svc == [{"name": "echo", "port": 7, "protocol": "tcp", "aliases": [], "comment": None},
    {"name": "daytime", "port": 13, "protocol": "udp", "aliases": [], "comment": "Daytime"}, {"name": "ftp", "port": 21, "protocol": "tcp", "aliases": ["fil-transfer", "ftpd"], "comment": None}], svc)
pr = js('winfiles.protocols("%s")' % put("protocol", "ip 0 IP # internet\r\nicmp 1 ICMP\r\n"))
check("protocols", pr == [{"name": "ip", "number": 0, "aliases": ["IP"], "comment": "internet"}, {"name": "icmp", "number": 1, "aliases": ["ICMP"], "comment": None}], pr)
boot = js('winfiles.bootini("%s")' % put("boot.ini", '[boot loader]\r\ntimeout=30\r\ndefault=multi(0)disk(0)rdisk(0)partition(1)\\WINDOWS\r\n[operating systems]\r\nmulti(0)disk(0)rdisk(0)partition(1)\\WINDOWS="Microsoft Windows XP Professional" /noexecute=optin /fastdetect\r\nC:\\="Earlier Windows"\r\n'))
check("boot.ini: timeout, default, systems", boot["timeout"] == 30 and boot["default"].endswith("\\WINDOWS") and len(boot["systems"]) == 2
      and boot["systems"][0]["name"] == "Microsoft Windows XP Professional" and boot["systems"][0]["options"] == "/noexecute=optin /fastdetect" and boot["systems"][1]["path"] == "C:\\", boot)

TASK = """<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Author>Contoso</Author><Description>Cleans up ünïcode</Description><URI>\\Contoso\\Cleanup</URI><Date>2026-01-02T03:04:05</Date></RegistrationInfo>
  <Triggers>
    <LogonTrigger><Enabled>true</Enabled></LogonTrigger>
    <TimeTrigger><StartBoundary>2026-02-03T04:05:06</StartBoundary><Enabled>false</Enabled><Repetition><Interval>PT1H</Interval></Repetition></TimeTrigger>
  </Triggers>
  <Principals><Principal id="Author"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
  <Settings><Enabled>false</Enabled><Hidden>true</Hidden></Settings>
  <Actions Context="Author"><Exec><Command>C:\\Tools\\clean.exe</Command><Arguments>/all /quiet</Arguments><WorkingDirectory>C:\\Tools</WorkingDirectory></Exec></Actions>
</Task>"""
t = js('winfiles.task("%s")' % put("task", b"\xff\xfe" + TASK.encode("utf-16-le")))
check("task: registration", t["uri"] == "\\Contoso\\Cleanup" and t["author"] == "Contoso" and t["description"] == "Cleans up ünïcode" and t["date"] == "2026-01-02T03:04:05", t)
check("task: enabled and hidden", t["enabled"] is False and t["hidden"] is True, t)
check("task: principal", t["principal"] == {"user": "S-1-5-18", "run_level": "HighestAvailable", "logon_type": None}, t["principal"])
check("task: triggers", [(x["type"], x["enabled"], x["start"]) for x in t["triggers"]] == [("LogonTrigger", True, None), ("TimeTrigger", False, "2026-02-03T04:05:06")] and t["triggers"][1]["data"]["Repetition"]["Interval"] == "PT1H", t["triggers"])
check("task: action", t["actions"] == [{"type": "Exec", "command": "C:\\Tools\\clean.exe", "arguments": "/all /quiet", "working_directory": "C:\\Tools", "data": {"Command": "C:\\Tools\\clean.exe", "Arguments": "/all /quiet", "WorkingDirectory": "C:\\Tools"}}], t["actions"])

UNATTEND = """<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="specialize"><component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64"><ComputerName>BUILD-01</ComputerName><TimeZone>W. Europe Standard Time</TimeZone><ProductKey>AAAAA-BBBBB-CCCCC-DDDDD-EEEEE</ProductKey></component></settings>
  <settings pass="oobeSystem"><component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64">
    <UserAccounts><AdministratorPassword><Value>c2VjcmV0QWRtaW4=</Value><PlainText>false</PlainText></AdministratorPassword>
      <LocalAccounts><LocalAccount><Name>alice</Name><Group>Administrators</Group><DisplayName>Alice</DisplayName><Password><Value>hunter2</Value><PlainText>true</PlainText></Password></LocalAccount>
        <LocalAccount><Name>bob</Name><Group>Users</Group></LocalAccount></LocalAccounts></UserAccounts>
    <AutoLogon><Password><Value>hunter2</Value></Password><Enabled>true</Enabled><Username>alice</Username></AutoLogon>
  </component></settings>
</unattend>"""
u = js('winfiles.unattend("%s")' % put("unattend.xml", UNATTEND))
check("unattend: computer name, time zone, product key", (u["computer_name"], u["time_zone"], u["product_key"]) == ("BUILD-01", "W. Europe Standard Time", "AAAAA-BBBBB-CCCCC-DDDDD-EEEEE"), u)
check("unattend: two passes", [p["pass"] for p in u["passes"]] == ["specialize", "oobeSystem"], u["passes"])
check("unattend: accounts, and which have a password", [(a["name"], a["has_password"]) for a in u["accounts"]] == [("alice", True), ("bob", False), ("Administrator", True)], u["accounts"])
dump = json.dumps(u)
check("unattend: no password value leaves the file by default", "hunter2" not in dump and "c2VjcmV0QWRtaW4=" not in dump and "<redacted>" in dump, dump[:300])
u2 = js('winfiles.unattend("%s", {secrets: true})' % os.path.join(work, "unattend.xml"))
check("unattend: {secrets: true} shows them", "hunter2" in json.dumps(u2) and "c2VjcmV0QWRtaW4=" in json.dumps(u2))
check("unattend in UTF-16 too", js('winfiles.unattend("%s")' % put("unattend16.xml", b"\xff\xfe" + UNATTEND.replace("utf-8", "utf-16").encode("utf-16-le")))["computer_name"] == "BUILD-01")

def err(expr):
    s = os.path.join(work, "err.dksh"); open(s, "w").write('import "%s" as winfiles\n%s\n' % (MODULE, expr))
    return subprocess.run([DKSH, s], capture_output=True, text=True, timeout=60)
r = err('winfiles.task("%s")' % os.path.join(work, "unattend.xml"))
check("a task that is another XML file is refused, naming it", r.returncode != 0 and "not a scheduled task" in r.stderr and "unattend" in r.stderr, r.stderr[:300])
r = err('winfiles.unattend("%s")' % os.path.join(work, "task"))
check("an answer file that is something else is refused", r.returncode != 0 and "not an answer file" in r.stderr, r.stderr[:300])
r = err('winfiles.hosts("%s")' % os.path.join(work, "missing"))
check("a missing file is said so", r.returncode != 0 and "is not a file" in r.stderr, r.stderr[:300])
r = err('winfiles.unattend("%s", {secret: true})' % os.path.join(work, "unattend.xml"))
check("an unknown option is refused", r.returncode != 0 and 'no option "secret"' in r.stderr, r.stderr[:300])
r = err('winfiles.task("%s")' % put("broken.xml", "<Task><Oops"))
check("broken XML ends in an error, not a crash", r.returncode != 0 and "panic" not in r.stderr, r.stderr[:300])
check("an empty hosts file has no entries", js('winfiles.hosts("%s")' % put("empty", "")) == [])

shutil.rmtree(work, ignore_errors=True)
print("winfiles: %d of %d checks passed" % (checks - len(failed), checks))
sys.exit(1 if failed else 0)
