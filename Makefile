# make        build MiQat and open it
# make build  build only
# make two    open MiQat twice, as two separate people
# make test   run the package tests
# make dmg    build a disk image to share
# make clean  remove the build folder and the generated project
.PHONY: run build two test dmg clean

run:
	@scripts/run.sh run

build:
	@scripts/run.sh build

two:
	@scripts/run.sh two

test:
	@scripts/run.sh test

dmg:
	@scripts/run.sh dmg

clean:
	@scripts/run.sh clean
