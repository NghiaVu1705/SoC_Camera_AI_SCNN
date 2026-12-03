"""Public-dataset training round (01/11/2026): adapters from openly licensed datasets to the dev graphs.

Scope: development training of the four dev graphs on PUBLIC data that the owner asked to download (no account,
no click-through terms; licences recorded in ~/Documents/EITS-public-datasets/LEDGER.json). Nothing is labelled by a
model. Every public record carries label provenance ``publisher`` (the training vocabulary), but some entities and
geometry are BUILDER DERIVATIONS of publisher labels, declared per entity in the records, counted per sample in
``provenance["derived_by_builder"]`` and totalled in train_public summaries and evaluate_public reports
(``derived_by_builder``): COCO riders (persons on two-wheelers) and heads (from face keypoints), composite
``*_with_riders`` vehicle boxes (COCO merges, HELMET's own unit) and the synthesised CCPD vehicle ROI.
``train_public --data rc3`` additionally reads the project's admitted rc3 adapter for helmet and OCR through the project
loader, with that adapter's own label sources (including unreviewed agent/human labels); this package never lists or
views project media or annotations itself.

Differences from the project loader, declared per record (``coverage``, ``corner_order``, ``target_policy``) or per run
(``train_public`` options, recorded in its summary.json):

* Coverage per record and category is a builder assumption about the publisher's labels: ``exhaustive`` and
  ``outside_vehicle_context`` (riders on vehicle-exhaustive images) authorise background negatives; ``partial``,
  ``partial_motorcycles_only`` and ``none`` do not. Negatives must be clear of every box of every category and of the
  ignore regions (the project loader allows negatives only after a reviewed-background binding, which public data
  cannot have). CCPD plates use ``negative_policy: builder_assumed_exhaustive`` (one plate per image).
* ``collision_keep_larger``: two objects of one category whose centres fall in one cell keep the larger one; the
  smaller one is left unsupervised (the project loader holds the whole sample).
* Composite source units (``motorcycle_with_riders``, ``bicycle_with_riders``) are used as vehicle boxes; the project
  loader admits individual units only.
* Public plate records store corners in the semantic TL, TR, BR, BL order instead of 'topmost vertex first'; OCR crops
  of CCPD drop the left 13.5 % (province glyph).
* Run options: central coarse positives (``--coarse-positive-cells central``, ``--coarse-central-radius``), oversize
  objects ignored (``--coarse-max-box``), corner regression on every cell inside the plate
  (``--plate-regression-cells inside``), negative subsampling (``--negative-ratio``, floors 64/16) and OCR corner
  jitter (``--ocr-corner-jitter``) on the train role.

Coarse graph: besides ``perception_coarse_dev_v1`` the Direction A graph ``perception_coarse_dev_v2`` (module
``coarse_graph_v2``, a separate pinned bundle) and the PM1-budgeted Direction A graphs ``perception_coarse_dev_a90`` /
``perception_coarse_dev_a95`` (module ``coarse_graph_pm1``, a third pinned bundle; ids and builder in ``coarse_graphs``)
can be trained, evaluated, tracked and demoed with ``--graph`` of
``train_public``, ``evaluate_public``, ``tracking_eval`` (detect-*), ``demo_video`` and ``video_proxy``; trained from
scratch its residual branches start near identity, and ``train_public --init-partial`` warm-starts the tensors whose
name and shape match another state (for example v1 weights). Without these options everything runs as before.

Box encoding of coarse weights (Direction B/C, ``coarse_box_b``): a state trained with ``--coarse-box-encoding log``
(``train_public``) or the default of ``train_coarse_batched`` holds ln(side/stride) in its size channels, and the state
file itself does not say so. Every command that decodes a saved coarse state (``evaluate_public`` coarse reports,
``tracking_eval detect-*``, ``demo_video``, ``video_proxy``) takes ``--box-encoding {linear,log}``. Without the option the
encoding recorded next to the state is used (the run's summary.json or start record direction_b_options.json, or a qat_record.json); a flag that contradicts the
record is refused, and a state with no record is read as ``linear`` with a warning on stderr (audit fix 07/11/2026:
weights of Direction B/C decoded as linear give boxes a few pixels wide with no error). Their outputs record
``box_encoding``, ``box_encoding_source`` (record, argument or default_no_record) and ``box_encoding_record``; the
detection caches of ``tracking_eval`` record them for ``log`` only (no key = linear, as before) and ``compare`` / ``tune``
refuse a directory that mixes weights, graphs or encodings. The library functions keep ``box_encoding="linear"`` as
their default.

Numbers produced from this package are measurements on public held-out splits or on the project's same-source dev;
they are not independent Vietnamese ground truth and do not close any product gate.
"""
