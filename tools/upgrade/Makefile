# aurora-upgrade: make install DESTDIR=... PREFIX=/usr
PREFIX ?= /usr
PYTHON ?= /usr/bin/python3
REPO := ../..

install:
	install -Dm0755 aurora-upgrade $(DESTDIR)$(PREFIX)/bin/aurora-upgrade
	install -Dm0644 aurora_owner.py $(DESTDIR)$(PREFIX)/bin/aurora_owner.py
	install -Dm0755 aurora-stage1-enrol.sh $(DESTDIR)$(PREFIX)/lib/aurora/aurora-stage1-enrol.sh
	install -Dm0755 aurora-auth-pty.sh $(DESTDIR)$(PREFIX)/lib/aurora/aurora-auth-pty.sh

check:
	sh -n aurora-stage1-enrol.sh
	sh -n aurora-auth-pty.sh
	cd $(REPO) && $(PYTHON) -I -m unittest discover -s tests -p 'test_upgrade.py' -v
	cd $(REPO) && $(PYTHON) -I -m unittest discover -s tests -p 'test_stage1_owner_enrol.py' -v

.PHONY: install check
