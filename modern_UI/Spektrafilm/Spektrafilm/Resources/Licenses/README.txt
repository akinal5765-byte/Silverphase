Licences and credits
====================

Silverphase is free software. This directory carries the full text of every
licence the application is distributed under, because a binary that ships
without them is not licensed to be shipped.

  Silverphase-GPL-3.0.txt
      The application and the C++ render engine, GPL-3.0-or-later. You have
      the right to the corresponding source code of this application:
      https://github.com/akinal5765-byte/Silverphase

  HSL mixer changes in Silverphase, 2026-12-18 (GPL-3.0-or-later)
      Adapted the chroma-dependent lightness response from SpektraLab's
      l2Hsl by Hanze Qiu to Oklab and bounded lightness in ProPhoto RGB.
      https://github.com/JamesQiu2005/SpektraLab/blob/8c8a8802ad4a09e55e679a3f1262ceec449f8ba2/app/SpektraLab/Sources/Engine/Layer2Kernel.swift

      Adapted prepare_prefilter and apply_prefilter from darktable's
      color equalizer, Copyright (C) 2024 darktable developers.
      The Metal version fits the two chroma channels on a coarse grid
      with edge weights and preserves grain in the original image.
      https://github.com/darktable-org/darktable/blob/43924cabe0316a0f0c3f92ff32004f0b1a892b69/data/kernels/colorequal.cl
      See Silverphase-GPL-3.0.txt for the licence and warranty disclaimer.

  Profiles-and-LUTs-CC-BY-SA-4.0.txt
      The 28 film and paper profiles, and the 8 baked print-preview LUTs
      derived from them, by Andrea Volpato, CC BY-SA 4.0.
      https://github.com/andreavolpato/spektrafilm
      Redistribution and derivatives must credit the author, link the
      project, and preserve that licence.

  Profiles-and-LUTs-CHANGELOG.txt
      What this application did and did not change about them. The
      original 28 profiles are unmodified; derived LUTs and the removal of
      former experimental additions are documented with their history.

  metal-cpp-Apache-2.0.txt
      metal-cpp, Apple's C++ bindings for Metal, Apache-2.0, compiled into
      the binary.

  Colour-BSD-3-Clause.txt
      Copyright 2013 Colour Developers. The BSD notice for Colour-derived
      colour-science data; see Runtime-Data-SOURCES.md for evidence and limits.

  Silverphase-Artwork-CC-BY-SA-4.0.txt / Silverphase-Artwork-NOTICE.md
      Project-controlled generated artwork and icon contributions; third-party
      brand/packaging rights and photographs are outside this grant.

  Runtime-Data-SOURCES.md
      Runtime dataset sources and remaining provenance questions.

  SpektraLab-BW-PROFILES-NOTICE.md
      Hanze Qiu's notice for the independently constructed B&W product data.
      SpektraLab-CINESTILL-NOTICE.md additionally preserves the upstream
      notice for the CineStill 800T metadata alias and back-reflection model.
      The adopted SpektraLab README licenses film/paper profiles CC BY-SA 4.0.
      Adoption, source commit and hashes: engine/resources_product/UPSTREAM.json
      in the corresponding source repository. This data is distinct from
      Andrea Volpato's original profile collection.

  Final output gamut mapping (source code)
      The host-side CAM16 chroma knee follows Hanze Qiu's SpektraLab commit
      d661b3b957adfd0fa90259d7c3b67cfe0d996165 (GPL-3.0-or-later), shared by
      Silverphase's macOS and iOS output transforms. No material data changed.

Silverphase is an independent derivative of Hanze Qiu's SpektraLab (https://github.com/JamesQiu2005/SpektraLab).
The first link above is for Silverphase's corresponding source. The film
simulation, measured profiles and print+scan model originate in Andrea
Volpato's spektrafilm at the second link. Silverphase is not affiliated with
or endorsed by either original project.
