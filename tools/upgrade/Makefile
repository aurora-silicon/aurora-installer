# aurora-upgrade: make install DESTDIR=... PREFIX=/usr
PREFIX ?= /usr
PYTHON ?= /usr/bin/python3
REPO := ../..

install:
	install -Dm0755 aurora-upgrade $(DESTDIR)$(PREFIX)/bin/aurora-upgrade

check:
	cd $(REPO) && $(PYTHON) -I -m unittest discover -s tests -p 'test_upgrade.py' -v

.PHONY: install check
