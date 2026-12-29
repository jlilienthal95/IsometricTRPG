class_name WindEffectInstance
extends EffectInstance

# direction now lives on EffectInstance itself (Vector3i, shared by wind and
# magnetics); redeclaring it here was a parse error. Nothing references this
# subclass any more.
