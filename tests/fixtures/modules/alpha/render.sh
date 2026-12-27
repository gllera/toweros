# fixture render.sh: records what it was given
env | LC_ALL=C sort > /etc/alpha.env
echo "$LAYER" > /etc/alpha.layer
