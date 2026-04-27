# Makefile for Warp - Relativistic Space Shooter

GODOT=./bin/godot
PATH_ARG=--path .

.PHONY: help run edit clean

help:
	@echo "Usage:"
	@echo "  make run   - Run the game"
	@echo "  make edit  - Open project in Godot Editor"
	@echo "  make clean - Remove imported assets and temporary files"

import:
	@echo "Importing assets..."
	-$(GODOT) --editor --quit --headless $(PATH_ARG)

run:
	$(GODOT) $(PATH_ARG)

edit:
	$(GODOT) -e $(PATH_ARG)

clean:
	rm -rf .godot/
	@echo "Cleaned imported assets."
