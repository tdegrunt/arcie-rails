# The demo app on http://app.<environment>.orb.local:4000/arcie, in the devcontainer:
#   bin/de exec overmind start
# overmind sets PORT per process, so the server's is set here
web: PORT=4000 ARCIE_EDITABLE_ROWS=500000 bundle exec rake dummy
css: bundle exec rake dummy:tailwind:watch
