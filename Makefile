.PHONY: diagrams site serve

diagrams:
	python3 docs/diagrams/generate_diagrams.py

site: diagrams
	python3 docs/site/build.py --out build/site --check

serve: site
	python3 -m http.server 8088 --directory build/site
