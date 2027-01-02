#!/usr/bin/env python3
"""Upload a fixed, verified Night Owl staging IPA. Offline validation is default.

Apple API 4.1 schemas: BuildUploadCreateRequest, BuildUploadFileCreateRequest,
BuildUploadFileUpdateRequest, Checksums and DeliveryFileUploadOperation.
https://developer.apple.com/documentation/appstoreconnectapi/build-uploads

No credentials are read unless --upload is explicitly supplied. No App Review,
tester, encryption-attestation, account, or credential mutations are supported.
"""
import argparse
import base64
import contextlib
import fcntl
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import plistlib
import re
import socket
import stat
import subprocess
import tempfile
import time
from urllib.parse import urlencode, urlsplit
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CANDIDATE = ROOT / 'build/ios-signing/878a941966aa06baf8a03dcf99d33464fc9d2b88-1.0.0-1-staging'
DEFAULT_IPA = CANDIDATE / 'internal-only/export/night_owl_ub.ipa'
APP_ID = '6830714135'
BUNDLE = 'com.nightowl.ub.nightOwlUb'
TEAM = 'DAVM2JZ4NN'
VERSION, BUILD = '1.0.0', '1'
SHA256 = '1f1c2842db3408a86b88156f51bee4dcaa87f452e334e27178ac1c633dcef0b5'
IPA_SIZE = 33639829
DEFAULT_STATE = CANDIDATE / 'internal-only/direct-upload-state.json'
INTERNAL_ONLY = True
EXPECTED_AUDIENCE = 'INTERNAL_ONLY'
EXTERNAL_CANDIDATE = ROOT / 'build/ios-signing/67e8b1c79764285df6cd21981e066b62790eac70-1.0.0-2-staging-external'
EXTERNAL_CANDIDATE_3 = ROOT / 'build/ios-signing/d56e6efcf10dd98d567a388e05aa4c52a3393a65-1.0.0-3-staging-external'
EXTERNAL_CANDIDATE_4 = ROOT / 'build/ios-signing/b2d58f21c53b3d416bd6d20a6b9ec4ea20dd201e-1.0.0-4-staging-external'
EXTERNAL_CANDIDATE_5 = ROOT / 'build/ios-signing/b6485747d75594ceb09f43442eb6aea7dabaae90-1.0.0-5-staging-external'
EXTERNAL_CANDIDATE_6 = ROOT / 'build/ios-signing/24d7eaadb2a2d767df439fedd069ebeb1809b002-1.0.0-6-staging-external'
EXTERNAL_CANDIDATE_7 = ROOT / 'build/ios-signing/24826ef1a50818703d7d6a5c5fd832843032109a-1.0.0-7-staging-external'
EXTERNAL_CANDIDATE_8 = ROOT / 'build/ios-signing/e0dd6c35e1494e2f9c1787e75e5af4546f0f89d1-1.0.0-8-staging-external'
EXTERNAL_CANDIDATE_9 = ROOT / 'build/ios-signing/8babb224b44d8d6dfa7f7d9a59ed9c590328f2d3-1.0.0-9-staging-external'
EXTERNAL_CANDIDATE_10 = ROOT / 'build/ios-signing/36bd491b4b68d67c78ccb9c68239d83e08563b4a-1.0.0-10-staging-external'
EXTERNAL_CANDIDATE_11 = ROOT / 'build/ios-signing/0b68ce5abbf7a381e810b6d2e091b9f3a9c7580a-1.0.0-11-staging-external'
EXTERNAL_CANDIDATE_12 = ROOT / 'build/ios-signing/8d9582288ab85869423f10788bbe067c74747fe7-1.0.0-12-staging-external'
EXTERNAL_CANDIDATE_13 = ROOT / 'build/ios-signing/0acfc825f1cb68bfc6bf0135e6b056c64cc6edc9-1.0.0-13-staging-external'
EXTERNAL_CANDIDATE_14 = ROOT / 'build/ios-signing/38a9e29ba82cb164994c6e2b1030581221e25497-1.0.0-14-staging-external'
EXTERNAL_CANDIDATE_15 = ROOT / 'build/ios-signing/653b3ba9f990181895fd1844ac3ede612b6d847c-1.0.0-15-staging-external'
EXTERNAL_CANDIDATE_16 = ROOT / 'build/ios-signing/09d2b6892b9f025a1e6f4e8c6b6cefc5dcb89975-1.0.0-16-staging-external'
EXTERNAL_CANDIDATE_17 = ROOT / 'build/ios-signing/1dd5f25048eef31bf7cd28f1c9ab9ae11f838493-1.0.0-17-staging-external'
EXTERNAL_CANDIDATE_18 = ROOT / 'build/ios-signing/034d39d626b3bc90eed727f38b31b1d4ccf2285a-1.0.0-18-staging-external'
EXTERNAL_CANDIDATE_19 = ROOT / 'build/ios-signing/bb1fddf50888f920913625babe393e3dc8319f3b-1.0.0-19-staging-external'
EXTERNAL_CANDIDATE_20 = ROOT / 'build/ios-signing/5888e1c1ed6c3b2c5b3a786a52cce837d9b3bcd1-1.0.0-20-staging-external'
EXTERNAL_CANDIDATE_21 = ROOT / 'build/ios-signing/88e7806bcd130db660661f28e51fd97631404ee1-1.0.0-21-staging-external'
EXTERNAL_CANDIDATE_22 = ROOT / 'build/ios-signing/2af63eb4050449d55acc465746fd4b0f01aff353-1.0.0-22-staging-external'
EXTERNAL_CANDIDATE_23 = ROOT / 'build/ios-signing/8e0a4a753cca1d1cb4f621edbddc9e86df0a46fb-1.0.0-23-staging-external'
EXTERNAL_CANDIDATE_24 = ROOT / 'build/ios-signing/6d7d5fb5367161725637a27835f45dbec04b95e6-1.0.0-24-staging-external'
EXTERNAL_CANDIDATE_25 = ROOT / 'build/ios-signing/b199718b4bbd775321c95d5b9476960d32767dd5-1.0.0-25-staging-external'
EXTERNAL_CANDIDATE_26 = ROOT / 'build/ios-signing/e7554dda49a7696abefa70cc3a07f96cf50c320e-1.0.0-26-staging-external'
EXTERNAL_CANDIDATE_27 = ROOT / 'build/ios-signing/820ac59044e1d44d7c53a4896c6addca36ef8fab-1.0.0-27-staging-external'
EXTERNAL_CANDIDATE_28 = ROOT / 'build/ios-signing/94458117a8f1d3eb504384e959087c23f276299c-1.0.0-28-staging-external'
EXTERNAL_CANDIDATE_29 = ROOT / 'build/ios-signing/79f65077d40bd8d472f746c45a438315a8f14413-1.0.0-29-staging-external'
EXTERNAL_CANDIDATE_30 = ROOT / 'build/ios-signing/aa89546851715c947f9e42ca97a97e8e7e6f0dcb-1.0.0-30-staging-external'
EXTERNAL_CANDIDATE_31 = ROOT / 'build/ios-signing/7b8b1c6bb13f68f0903827b0e0310c27d383062b-1.0.0-31-staging-external'
EXTERNAL_CANDIDATE_32 = ROOT / 'build/ios-signing/9dd16c9b2531694d689ffeff185bc1d57bfd6017-1.0.0-32-staging-external'
EXTERNAL_CANDIDATE_33 = ROOT / 'build/ios-signing/0e7b968d9b13b826c1f613b2900d7b55ce600014-1.0.0-33-staging-external'
EXTERNAL_CANDIDATE_34 = ROOT / 'build/ios-signing/0ff84c1ad41e049d8fd92b35621c4db33437176b-1.0.0-34-staging-external'
EXTERNAL_CANDIDATE_35 = ROOT / 'build/ios-signing/ff62e7cace3fc9a755affe4f6188642032660687-1.0.0-35-staging-external'
EXTERNAL_CANDIDATE_36 = ROOT / 'build/ios-signing/c3e6eaadf0626b55a55e632e2f55008ac59806f6-1.0.0-36-staging-external'
EXTERNAL_CANDIDATE_37 = ROOT / 'build/ios-signing/83cbfd7492bfdfbd25fd47e5a00e43c9528f1e59-1.0.0-37-staging-external'
EXTERNAL_CANDIDATE_38 = ROOT / 'build/ios-signing/5ec24d84cf1c1f5e806a539d63d496b0038b9695-1.0.0-38-staging-external'
EXTERNAL_CANDIDATE_39 = ROOT / 'build/ios-signing/d74ca77e41d85c950b05254b4e7e27fb4a0770ff-1.0.0-39-staging-external'
EXTERNAL_CANDIDATE_40 = ROOT / 'build/ios-signing/b826589a766b4ce65fab31e83fe51de3fc67ef83-1.0.0-40-staging-external'
EXTERNAL_CANDIDATE_41 = ROOT / 'build/ios-signing/29f9ff4eb2a12e8ec34cba4139618e7116f8c3a2-1.0.0-41-staging-external'
EXTERNAL_CANDIDATE_42 = ROOT / 'build/ios-signing/7046ecc8d81bc155b3940c561b436214e1ed45b4-1.0.0-42-staging-external'
EXTERNAL_CANDIDATE_43 = ROOT / 'build/ios-signing/21f9bd1880d90baaee86b41635fbfbe5b1990e1b-1.0.0-43-staging-external'
EXTERNAL_CANDIDATE_44 = ROOT / 'build/ios-signing/5c47d5456b53d0f42abbc08fec527ee5b1c54bb0-1.0.0-44-staging-external'
PROFILES = {
    'internal-staging-1': {
        'CANDIDATE': CANDIDATE, 'DEFAULT_IPA': DEFAULT_IPA, 'DEFAULT_STATE': DEFAULT_STATE,
        'BUILD': BUILD, 'SHA256': SHA256, 'IPA_SIZE': IPA_SIZE,
        'INTERNAL_ONLY': True, 'EXPECTED_AUDIENCE': 'INTERNAL_ONLY'},
    'external-staging-2': {
        'CANDIDATE': EXTERNAL_CANDIDATE,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE / 'direct-upload-state.json',
        'BUILD': '2', 'SHA256': '6a226eed784a60a4136405df6598106e3545e4c0b315acb64905ce9176b7cfda',
        'IPA_SIZE': 33639969, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-3': {
        'CANDIDATE': EXTERNAL_CANDIDATE_3,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_3 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_3 / 'direct-upload-state.json',
        'BUILD': '3', 'SHA256': '0cccb95a1d11c8d9090ad9a5f35d1351eeeaf74d3318913570b0a9bfd33526e3',
        'IPA_SIZE': 33646028, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-4': {
        'CANDIDATE': EXTERNAL_CANDIDATE_4,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_4 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_4 / 'direct-upload-state.json',
        'BUILD': '4', 'SHA256': '3aef80816d0e9e7f045ae89e652522de8f0d41d0a2cb61449e9299dd215ac6b7',
        'IPA_SIZE': 33649006, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-5': {
        'CANDIDATE': EXTERNAL_CANDIDATE_5,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_5 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_5 / 'direct-upload-state.json',
        'BUILD': '5', 'SHA256': '1ee602efc876adbf520fb9984072b488483a7a929e7344fc5c7ca3c91a97368f',
        'IPA_SIZE': 33646148, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-6': {
        'CANDIDATE': EXTERNAL_CANDIDATE_6,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_6 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_6 / 'direct-upload-state.json',
        'BUILD': '6', 'SHA256': 'c7f01c2523f7424cd71f3031b0df2d70e1a0196392352e58a95359cb01db146d',
        'IPA_SIZE': 33726842, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-7': {
        'CANDIDATE': EXTERNAL_CANDIDATE_7,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_7 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_7 / 'direct-upload-state.json',
        'BUILD': '7', 'SHA256': '00774b3c6d4dece186d612884d3a4aa7c0c9a71268722546b913a9c89a1829ee',
        'IPA_SIZE': 34803022, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-8': {
        'CANDIDATE': EXTERNAL_CANDIDATE_8,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_8 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_8 / 'direct-upload-state.json',
        'BUILD': '8', 'SHA256': '06ba58411f3f31a85a4a9d29298718b30263bd7e3ca7ea9641d4110e2759266f',
        'IPA_SIZE': 34827812, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-9': {
        'CANDIDATE': EXTERNAL_CANDIDATE_9,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_9 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_9 / 'direct-upload-state.json',
        'BUILD': '9', 'SHA256': '09921b94506c686500cbe10fe1be57e89a73e9b95e7d203b6dbeedd250804235',
        'IPA_SIZE': 34955954, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-10': {
        'CANDIDATE': EXTERNAL_CANDIDATE_10,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_10 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_10 / 'direct-upload-state.json',
        'BUILD': '10', 'SHA256': 'ca20cec06e82ee620046e6243b16c35d8e746ffd67ce50fa6645b7124040f7ca',
        'IPA_SIZE': 35055707, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-11': {
        'CANDIDATE': EXTERNAL_CANDIDATE_11,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_11 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_11 / 'direct-upload-state.json',
        'BUILD': '11', 'SHA256': 'd50b0bc2233de3e22097477e352a9240177f00e640f4e25261cc1923f6b8ca6e',
        'IPA_SIZE': 35070134, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-12': {
        'CANDIDATE': EXTERNAL_CANDIDATE_12,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_12 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_12 / 'direct-upload-state.json',
        'BUILD': '12', 'SHA256': 'bb9b7287adc536a472d3709446b8f2c97d148c46fe93f9c6417112114faa8e45',
        'IPA_SIZE': 35091763, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-13': {
        'CANDIDATE': EXTERNAL_CANDIDATE_13,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_13 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_13 / 'direct-upload-state.json',
        'BUILD': '13', 'SHA256': 'cf1852697d66949737a0357f97ff0d11891c73e07f60a809809b5fcd77e6b02c',
        'IPA_SIZE': 36632875, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-14': {
        'CANDIDATE': EXTERNAL_CANDIDATE_14,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_14 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_14 / 'direct-upload-state.json',
        'BUILD': '14', 'SHA256': 'b8f9f9356f9d87ced3a0938412242b61a2b36823027c11246f189e05995b15c2',
        'IPA_SIZE': 59317830, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-15': {
        'CANDIDATE': EXTERNAL_CANDIDATE_15,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_15 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_15 / 'direct-upload-state.json',
        'BUILD': '15', 'SHA256': '9b5f4a8497182a690713d192fdff172e86c91fce24ee52af45bdef91712e73d5',
        'IPA_SIZE': 59319879, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-16': {
        'CANDIDATE': EXTERNAL_CANDIDATE_16,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_16 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_16 / 'direct-upload-state.json',
        'BUILD': '16', 'SHA256': 'fd2a5b01c274df0a01f7dbd9df29e3e8d1efa907944493b4a4ac462ed7fff28f',
        'IPA_SIZE': 59380939, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-17': {
        'CANDIDATE': EXTERNAL_CANDIDATE_17,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_17 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_17 / 'direct-upload-state.json',
        'BUILD': '17', 'SHA256': '7a478e163950a9787cda5e4504e5240e1061c29bed7dc1907244d47c8e29d8c7',
        'IPA_SIZE': 59410058, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-18': {
        'CANDIDATE': EXTERNAL_CANDIDATE_18,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_18 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_18 / 'direct-upload-state.json',
        'BUILD': '18', 'SHA256': 'a766dd27ac1e234c0c2b35829df9d8b5513d2fc862ee3dc926e9575928bb8b94',
        'IPA_SIZE': 63848031, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-19': {
        'CANDIDATE': EXTERNAL_CANDIDATE_19,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_19 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_19 / 'direct-upload-state.json',
        'BUILD': '19', 'SHA256': 'b7190eccb2a5198d6c84944c11c36d38d8191015a5017b6e216439b210c81962',
        'IPA_SIZE': 63856818, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-20': {
        'CANDIDATE': EXTERNAL_CANDIDATE_20,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_20 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_20 / 'direct-upload-state.json',
        'BUILD': '20', 'SHA256': '53c00443ce5c11ba8f469b5b47a2dff3309d51fcea919652f92aa4b98a580dd0',
        'IPA_SIZE': 65042897, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-21': {
        'CANDIDATE': EXTERNAL_CANDIDATE_21,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_21 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_21 / 'direct-upload-state.json',
        'BUILD': '21', 'SHA256': '065c8d6f0489efb17389c97c27b0d81747a3dc096cc7d2431f0a485b1cfea955',
        'IPA_SIZE': 64745363, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-22': {
        'CANDIDATE': EXTERNAL_CANDIDATE_22,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_22 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_22 / 'direct-upload-state.json',
        'BUILD': '22', 'SHA256': '6a3f4deafaa409ec10891fca8258c770eb03a31b503ba98df229b79155d69b02',
        'IPA_SIZE': 64744200, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-23': {
        'CANDIDATE': EXTERNAL_CANDIDATE_23,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_23 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_23 / 'direct-upload-state.json',
        'BUILD': '23', 'SHA256': '8d8db4ee290610c9d4833cd40c44845d7ec4021392f6332fa5e83f3c4bf21f8b',
        'IPA_SIZE': 64735600, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-24': {
        'CANDIDATE': EXTERNAL_CANDIDATE_24,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_24 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_24 / 'direct-upload-state.json',
        'BUILD': '24', 'SHA256': '7d59a1bc6fd908ba131ca9144434abe8c26244edd31600ffb2437c7c4abe76dc',
        'IPA_SIZE': 64771487, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-25': {
        'CANDIDATE': EXTERNAL_CANDIDATE_25,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_25 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_25 / 'direct-upload-state.json',
        'BUILD': '25', 'SHA256': 'a73cd9fbb8d9d2c8d0a0766c572d1c7cdade4d58416931c86aa5af132bd7e000',
        'IPA_SIZE': 64814987, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-26': {
        'CANDIDATE': EXTERNAL_CANDIDATE_26,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_26 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_26 / 'direct-upload-state.json',
        'BUILD': '26', 'SHA256': '9de9a5aa2c49ae364e65b274a7809563f98f21a0eba66389c64f83d0ded705fc',
        'IPA_SIZE': 64875869, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-27': {
        'CANDIDATE': EXTERNAL_CANDIDATE_27,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_27 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_27 / 'direct-upload-state.json',
        'BUILD': '27', 'SHA256': '9096cafa95c57da19db4dfba05c7a0a1f60153a343a5e424d1c06536c749dd90',
        'IPA_SIZE': 64899707, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-28': {
        'CANDIDATE': EXTERNAL_CANDIDATE_28,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_28 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_28 / 'direct-upload-state.json',
        'BUILD': '28', 'SHA256': '6642e4d9f4ff4ffdb15ebd0040ac9fce175b8b1b03afcf4e1411dbcf5c3e383a',
        'IPA_SIZE': 64915666, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-29': {
        'CANDIDATE': EXTERNAL_CANDIDATE_29,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_29 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_29 / 'direct-upload-state.json',
        'BUILD': '29', 'SHA256': '3e51a94c0507552e8aaf1f2e389f172de0ff21a5c4fb583e1273306f948359e8',
        'IPA_SIZE': 64885394, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-30': {
        'CANDIDATE': EXTERNAL_CANDIDATE_30,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_30 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_30 / 'direct-upload-state.json',
        'BUILD': '30', 'SHA256': 'c57a8dd7300a9271b6b307202f84af119209b5fef78cb45c39b247fd0de37bd1',
        'IPA_SIZE': 65273230, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-31': {
        'CANDIDATE': EXTERNAL_CANDIDATE_31,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_31 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_31 / 'direct-upload-state.json',
        'BUILD': '31', 'SHA256': '9da86a7c841af5e45e1e3a407bf2d1f95b8f45c0f24a53def87736df1344f41a',
        'IPA_SIZE': 65284960, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-32': {
        'CANDIDATE': EXTERNAL_CANDIDATE_32,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_32 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_32 / 'direct-upload-state.json',
        'BUILD': '32', 'SHA256': '03954cf89670a547ce70fb8dd68b0ac1e027ea77b4b22fde6cdfa36caf1df6eb',
        'IPA_SIZE': 65315080, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-33': {
        'CANDIDATE': EXTERNAL_CANDIDATE_33,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_33 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_33 / 'direct-upload-state.json',
        'BUILD': '33', 'SHA256': '48329e27af63fb35dffe21b9c1b0e5675bd378add0c005dffae98b1ad893e500',
        'IPA_SIZE': 65524913, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-34': {
        'CANDIDATE': EXTERNAL_CANDIDATE_34,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_34 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_34 / 'direct-upload-state.json',
        'BUILD': '34', 'SHA256': '74147742683ff52f12d572cdeee5df0295ba9ee5b31b16bfa0a48480d1aa66f3',
        'IPA_SIZE': 65545684, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-35': {
        'CANDIDATE': EXTERNAL_CANDIDATE_35,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_35 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_35 / 'direct-upload-state.json',
        'BUILD': '35', 'SHA256': '63943dd15b1bad93e656034d88a3df8d4e6d1993c80aae3e021c45461c5a478e',
        'IPA_SIZE': 65625528, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-36': {
        'CANDIDATE': EXTERNAL_CANDIDATE_36,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_36 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_36 / 'direct-upload-state.json',
        'BUILD': '36', 'SHA256': '5243ae0c519a70d769ed2a8582497549f619887e5934793db2529771a306c9d5',
        'IPA_SIZE': 65624006, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-37': {
        'CANDIDATE': EXTERNAL_CANDIDATE_37,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_37 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_37 / 'direct-upload-state.json',
        'BUILD': '37', 'SHA256': '19dae220c44f2bd93c0520f2afd7264e1858ad9ae72255b491e2a587a26141e3',
        'IPA_SIZE': 65635507, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-38': {
        'CANDIDATE': EXTERNAL_CANDIDATE_38,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_38 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_38 / 'direct-upload-state.json',
        'BUILD': '38', 'SHA256': 'e2f9a8387391092fded1dab83ffa763500eb21c5f9e481b3fd1f07484f808b1c',
        'IPA_SIZE': 65633146, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-39': {
        'CANDIDATE': EXTERNAL_CANDIDATE_39,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_39 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_39 / 'direct-upload-state.json',
        'BUILD': '39', 'SHA256': 'b4c8ae04f6234439980e97013867b93f0ef90542d22bc4b21225c19753f24bf6',
        'IPA_SIZE': 65627855, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-40': {
        'CANDIDATE': EXTERNAL_CANDIDATE_40,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_40 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_40 / 'direct-upload-state.json',
        'BUILD': '40', 'SHA256': 'de5529cb60656fff51cd10d7b0ec734ed6b1679537aecf1c684d9f3458596d5a',
        'IPA_SIZE': 66226111, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-41': {
        'CANDIDATE': EXTERNAL_CANDIDATE_41,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_41 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_41 / 'direct-upload-state.json',
        'BUILD': '41', 'SHA256': 'b52b5855b4ee5e9cb5a71c7986a7ada10cb09e07f68ca9efa5e64ede5e4deff8',
        'IPA_SIZE': 71499666, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-42': {
        'CANDIDATE': EXTERNAL_CANDIDATE_42,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_42 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_42 / 'direct-upload-state.json',
        'BUILD': '42', 'SHA256': 'c3ffccb794fd741feb4653018864db4b34b5cd1c4c7dd752648a17008c71f86d',
        'IPA_SIZE': 71562342, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-43': {
        'CANDIDATE': EXTERNAL_CANDIDATE_43,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_43 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_43 / 'direct-upload-state.json',
        'BUILD': '43', 'SHA256': 'd86d7ea42edf0c067ffc02904f18416616521cd1f29b8284e4e606427766d603',
        'IPA_SIZE': 71563864, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
    'external-staging-44': {
        'CANDIDATE': EXTERNAL_CANDIDATE_44,
        'DEFAULT_IPA': EXTERNAL_CANDIDATE_44 / 'export/night_owl_ub.ipa',
        'DEFAULT_STATE': EXTERNAL_CANDIDATE_44 / 'direct-upload-state.json',
        'BUILD': '44', 'SHA256': '8c1318b387a9c3bf418f45426a786068986ed6ea5ea4a323dad1827ddfc259a5',
        'IPA_SIZE': 71690887, 'INTERNAL_ONLY': False, 'EXPECTED_AUDIENCE': 'APP_STORE_ELIGIBLE'},
}
API_HOST = 'api.appstoreconnect.apple.com'
API = 'https://' + API_HOST
UPLOAD_HOSTS = {'northamerica-1.object-storage.apple.com', *{
    'store-' + n + '.blobstore.apple.com' for n in
    ['037', '036', '035', '033', '032', '030', '028', '026', '025', '004']}}


class UploadError(Exception):
    """Messages contain no server payloads, credentials or signed URLs."""


def require(condition, message):
    if not condition:
        raise UploadError(message)


@contextlib.contextmanager
def candidate_profile(name):
    """Select fixed constants for this single-process command, then restore them."""
    require(name in PROFILES, 'Unknown fixed candidate profile.')
    values = PROFILES[name]
    previous = {key: globals()[key] for key in values}
    globals().update(values)
    try:
        yield
    finally:
        globals().update(previous)


def identifier(value):
    require(isinstance(value, str) and re.fullmatch(r'[A-Za-z0-9-]{1,100}', value),
            'Invalid resource identifier; stopped safely.')
    return value


# BuildUpload.Attributes.State carries Apple's processing messages (for example
# the ITMS-9xxxx upload warnings) as errors/warnings/infos lists of StateDetail
# {code, description}. The names follow Apple's published schema and are not
# yet confirmed against a live response, so they are parsed defensively.
NOTE_LISTS = ('errors', 'warnings', 'infos')
NOTE_FIELDS = ('code', 'description', 'message', 'detail', 'title')
MAX_NOTES, MAX_NOTE_FIELDS, MAX_NOTE_CHARS = 20, 5, 1000


def upload_notes(details):
    """Short code/description texts from a build upload's attributes.state.

    Best effort and never raises: an unexpected shape yields fewer notes, not
    a stopped upload. Only lists of objects are read, only string (or integer
    code) fields with code/description-like names are kept, and counts and
    lengths are capped.
    """
    notes = {}
    try:
        for kind in NOTE_LISTS:
            items = details.get(kind) if isinstance(details, dict) else None
            kept = []
            for item in items[:MAX_NOTES] if isinstance(items, list) else []:
                entry = {}
                for key, value in item.items() if isinstance(item, dict) else []:
                    if not (isinstance(key, str) and re.fullmatch(r'[A-Za-z0-9_]{1,40}', key)
                            and key.lower().endswith(NOTE_FIELDS)):
                        continue
                    if type(value) is int:
                        value = str(value)
                    if not isinstance(value, str):
                        continue
                    text = ''.join(c if c.isprintable() else ' ' for c in value).strip()
                    if text and len(entry) < MAX_NOTE_FIELDS:
                        entry[key] = text[:MAX_NOTE_CHARS]
                if entry:
                    kept.append(entry)
            if kept:
                notes[kind] = kept
    except Exception:
        return {}
    return notes


def validate_artifact(path):
    require(path.is_file() and not path.is_symlink(), 'IPA must be a regular file.')
    raw = path.read_bytes()
    require(len(raw) == IPA_SIZE and hashlib.sha256(raw).hexdigest() == SHA256,
            'IPA differs from the selected verified candidate.')
    with zipfile.ZipFile(path) as archive:
        info = plistlib.loads(archive.read('Payload/Runner.app/Info.plist'))
    marker = info.get('TFInternalTestingOnly')
    marker_matches = marker is True if INTERNAL_ONLY else marker is None or marker is False
    require(info.get('CFBundleIdentifier') == BUNDLE and
            info.get('CFBundleShortVersionString') == VERSION and
            info.get('CFBundleVersion') == BUILD and
            marker_matches,
            'IPA identity or internal-only marker mismatch.')
    # The fixed digest pins the already-verified Team DAVM2JZ4NN signature/profile.
    return raw


def create_upload_body():
    return {'data': {'type': 'buildUploads', 'attributes': {
        'cfBundleShortVersionString': VERSION, 'cfBundleVersion': BUILD,
        'platform': 'IOS'}, 'relationships': {
            'app': {'data': {'type': 'apps', 'id': APP_ID}}}}}


def reserve_file_body(upload_id, file_name):
    return {'data': {'type': 'buildUploadFiles', 'attributes': {
        'assetType': 'ASSET', 'fileName': file_name, 'fileSize': IPA_SIZE,
        'uti': 'com.apple.ipa'}, 'relationships': {'buildUpload': {
            'data': {'type': 'buildUploads', 'id': identifier(upload_id)}}}}}


def commit_file_body(file_id):
    # Match Apple's upload-testflight-build completeBuildUpload implementation.
    # Optional sourceFileChecksums is rejected by the live IPA endpoint; the
    # fixed SHA256 above still validates every byte before any network operation.
    return {'data': {'type': 'buildUploadFiles', 'id': identifier(file_id),
                     'attributes': {'uploaded': True}}}


def validate_url(url, api=False):
    require(isinstance(url, str) and not any(ord(c) < 33 for c in url),
            'Unsafe URL rejected.')
    parsed = urlsplit(url)
    try:
        port = parsed.port
    except ValueError:
        raise UploadError('Unsafe URL rejected.') from None
    require(parsed.scheme == 'https' and not parsed.username and not parsed.password
            and port in (None, 443) and not parsed.fragment, 'Unsafe URL rejected.')
    allowed = {API_HOST} if api else UPLOAD_HOSTS
    require(parsed.hostname in allowed, 'Unexpected destination host rejected.')
    if api:
        require(parsed.path.startswith('/v1/'), 'Unexpected API path rejected.')
    return parsed


def public_address(host):
    addresses = socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)
    addresses.sort(key=lambda value: value[0] != socket.AF_INET)
    for _, _, _, _, addr in addresses:
        ip = ipaddress.ip_address(addr[0])
        if ip.is_global:
            return str(ip)
    raise UploadError('Destination resolved to no public address.')


def config_quote(value):
    require(not any(c in value for c in '\r\n\x00'), 'Unsafe curl configuration value.')
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"') + '"'


class CurlTransport:
    """Strict TLS, no redirects/proxies/curlrc, secrets only on a private pipe."""
    def request(self, method, url, headers=None, body=b'', api=False):
        parsed = validate_url(url, api)
        require(method in ('GET', 'POST', 'PATCH', 'PUT'), 'Unsupported HTTP method.')
        address = public_address(parsed.hostname)
        resolved = '[' + address + ']' if ':' in address else address
        config = ['url = ' + config_quote(url), 'request = ' + config_quote(method),
                  'resolve = ' + config_quote(parsed.hostname + ':443:' + resolved)]
        for name, value in (headers or {}).items():
            require(re.fullmatch(r'[A-Za-z0-9-]+', name), 'Invalid header name.')
            if not api:
                require(name.lower() not in {
                    'authorization', 'proxy-authorization', 'cookie', 'host',
                    'connection', 'transfer-encoding'}, 'Unsafe upload header rejected.')
            config.append('header = ' + config_quote(name + ': ' + value))
        env = {k: v for k, v in os.environ.items() if k.lower() not in {
            'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy', 'curl_ca_bundle',
            'ssl_cert_file', 'ssl_cert_dir', 'sslkeylogfile'}}
        with tempfile.TemporaryFile() as payload:
            payload.write(body)
            payload.seek(0)
            if method != 'GET':
                config.append('data-binary = ' + config_quote('@/dev/fd/' + str(payload.fileno())))
            command = ['/usr/bin/curl', '-q', '--config', '-', '--silent', '--show-error',
                       '--proto', '=https', '--tlsv1.2', '--cacert', '/etc/ssl/cert.pem',
                       '--noproxy', '*', '--max-redirs', '0', '--connect-timeout', '30',
                       '--max-time', '180', '--max-filesize', '8388608',
                       '--write-out', '\n%{http_code}']
            result = subprocess.run(command, input=('\n'.join(config) + '\n').encode(),
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    pass_fds=(payload.fileno(),), env=env, timeout=190)
        require(result.returncode == 0, 'HTTPS request failed; remote outcome may be unknown.')
        response, _, code = result.stdout.rpartition(b'\n')
        require(code.isdigit(), 'Invalid HTTP response.')
        if not 200 <= int(code) < 300:
            codes = []
            if api:
                try:
                    for error in json.loads(response).get('errors', [])[:10]:
                        value = error.get('code')
                        if isinstance(value, str) and re.fullmatch(r'[A-Z0-9_.-]{1,80}', value):
                            codes.append(value)
                except (ValueError, AttributeError, TypeError):
                    pass
            suffix = ' (' + ', '.join(codes) + ')' if codes else ''
            raise UploadError('Apple request returned HTTP ' + code.decode() + suffix + '.')
        return response


def b64(value):
    return base64.urlsafe_b64encode(value).rstrip(b'=').decode()


class JWTSigner:
    def __init__(self, path, key_id, issuer=None, individual=False):
        # Do not resolve a symlink first: the submitted path itself must be private.
        require(not path.is_symlink(), 'Private key symlinks are not accepted.')
        real = path.resolve()
        require(ROOT not in real.parents, 'Private key must be outside the repository.')
        require(bool(individual) != bool(issuer), 'Choose individual key or team issuer ID.')
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric import ec
        descriptor = os.open(real, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(descriptor, 'rb') as stream:
            attrs = os.fstat(stream.fileno())
            require(stat.S_ISREG(attrs.st_mode) and attrs.st_uid == os.getuid() and
                    stat.S_IMODE(attrs.st_mode) == 0o600,
                    'Private key must be owner-only mode 0600.')
            self.key = serialization.load_pem_private_key(stream.read(), password=None)
        require(isinstance(self.key, ec.EllipticCurvePrivateKey) and
                isinstance(self.key.curve, ec.SECP256R1), 'An ES256 App Store Connect key is required.')
        self.key_id, self.issuer, self.individual = identifier(key_id), issuer, individual

    def token(self, method, path):
        from cryptography.hazmat.primitives import hashes
        from cryptography.hazmat.primitives.asymmetric import ec
        from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
        now = int(time.time())
        payload = {'iat': now, 'exp': now + 300, 'aud': 'appstoreconnect-v1'}
        # Scope is optional in Apple's JWT schema. BuildUploads rejected both
        # documented query and path-only GET scope forms during read-only checks.
        # Use the owner-approved Developer key role with a five-minute lifetime;
        # fixed app/file ownership checks below still constrain every mutation.
        payload.update({'sub': 'user'} if self.individual else {'iss': self.issuer})
        header = {'alg': 'ES256', 'kid': self.key_id, 'typ': 'JWT'}
        unsigned = b64(json.dumps(header, separators=(',', ':')).encode()) + '.' + b64(
            json.dumps(payload, separators=(',', ':')).encode())
        r, s = decode_dss_signature(self.key.sign(unsigned.encode(), ec.ECDSA(hashes.SHA256())))
        return unsigned + '.' + b64(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))


class Client:
    def __init__(self, transport, signer):
        self.transport, self.signer = transport, signer

    def call(self, method, path, body=None):
        require(path.startswith('/v1/'), 'Invalid API path.')
        headers = {'Authorization': 'Bearer ' + self.signer.token(method, path),
                   'Content-Type': 'application/json'}
        raw = self.transport.request(method, API + path, headers,
                                     json.dumps(body).encode() if body is not None else b'', api=True)
        try:
            return json.loads(raw)
        except (ValueError, UnicodeError):
            raise UploadError('Apple returned invalid JSON.') from None


def operations_for_file(operations, size):
    require(isinstance(operations, list) and bool(operations), 'No upload operations returned.')
    ordered = sorted(operations, key=lambda value: value.get('offset', -1))
    cursor = 0
    for operation in ordered:
        offset, length = operation.get('offset'), operation.get('length')
        require(type(offset) is int and type(length) is int and offset == cursor and length > 0,
                'Upload ranges overlap, have a gap, or are invalid.')
        cursor += length
        require(cursor <= size and operation.get('method') == 'PUT', 'Invalid upload range or method.')
        validate_url(operation.get('url'))
        headers = operation.get('requestHeaders', [])
        require(isinstance(headers, list), 'Invalid upload headers.')
        for header in headers:
            require(isinstance(header, dict) and isinstance(header.get('name'), str) and
                    isinstance(header.get('value'), str), 'Invalid upload header.')
    require(cursor == size, 'Upload operations do not cover the entire IPA.')
    return ordered


class Journal:
    def __init__(self, path):
        self.path = path
        identity = {'app_id': APP_ID, 'team_id': TEAM, 'bundle_id': BUNDLE,
                    'version': VERSION, 'build_number': BUILD, 'ipa_sha256': SHA256,
                    'environment': 'staging', 'internal_only': INTERNAL_ONLY}
        if path.exists():
            require(not path.is_symlink(), 'State file symlinks are not accepted.')
            self.data = json.loads(path.read_text())
            require(all(self.data.get(key) == value for key, value in identity.items()),
                    'State belongs to a different candidate.')
            require(set(self.data) <= set(identity) | {
                'phase', 'upload_id', 'file_id', 'updated_at_unix', 'apple_upload_state',
                'build_id', 'build_audience', 'processing_state', 'app_store_uploaded',
                'encryption_attestation_unchanged', 'app_review_submitted', 'publicly_released',
                'apple_upload_notes'},
                'Unexpected fields in upload state; reconcile manually.')
            for key in ('upload_id', 'file_id', 'build_id'):
                if key in self.data:
                    identifier(self.data[key])
        else:
            self.data = {**identity, 'phase': 'new'}

    def save(self, **changes):
        self.data.update(changes)
        self.data['updated_at_unix'] = int(time.time())
        fd, temp = tempfile.mkstemp(prefix='.asc-state-', dir=self.path.parent)
        try:
            with os.fdopen(fd, 'w') as stream:
                json.dump(self.data, stream, indent=2)
                stream.write('\n')
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temp, self.path)
        finally:
            if os.path.exists(temp):
                os.unlink(temp)


def query_path(path, **values):
    return path + '?' + urlencode(values)


def check_remote(client, journal):
    app = client.call('GET', '/v1/apps/' + APP_ID)['data']
    require(app.get('attributes', {}).get('bundleId') == BUNDLE, 'Remote app bundle mismatch.')
    builds = client.call('GET', query_path('/v1/builds', **{
        'filter[app]': APP_ID, 'filter[version]': BUILD,
        'filter[preReleaseVersion.version]': VERSION,
        'filter[preReleaseVersion.platform]': 'IOS', 'limit': 200}))
    require(not builds.get('links', {}).get('next'), 'Unexpected build pagination; reconcile manually.')
    if builds.get('data'):
        require(journal.data.get('upload_id'), 'Build already exists; no duplicate upload is allowed.')
    uploads = client.call('GET', query_path('/v1/apps/' + APP_ID + '/buildUploads', **{
        'filter[cfBundleVersion]': BUILD, 'filter[cfBundleShortVersionString]': VERSION,
        'filter[platform]': 'IOS', 'limit': 200}))
    require(not uploads.get('links', {}).get('next'), 'Unexpected upload pagination; reconcile manually.')
    for item in uploads.get('data', []):
        require(item.get('id') == journal.data.get('upload_id'),
                'A build upload already exists; no duplicate reservation is allowed.')
    if journal.data.get('upload_id'):
        require(any(item.get('id') == journal.data['upload_id'] for item in uploads.get('data', [])),
                'Saved upload is not bound to this app and version; no writes are allowed.')


def run_upload(client, transport, journal, raw, file_name, poll_seconds=900, sleep=time.sleep):
    require(len(raw) == IPA_SIZE and hashlib.sha256(raw).hexdigest() == SHA256,
            'Upload bytes differ from the fixed candidate.')
    check_remote(client, journal)
    phase = journal.data['phase']
    if not journal.data.get('upload_id'):
        require(phase == 'new', 'Prior upload creation outcome unknown; reconcile before retry.')
        journal.save(phase='creating_upload')
        created = client.call('POST', '/v1/buildUploads', create_upload_body())['data']
        journal.save(upload_id=identifier(created['id']), phase='upload_reserved')
    upload_id = identifier(journal.data['upload_id'])
    if not journal.data.get('file_id'):
        require(journal.data['phase'] == 'upload_reserved',
                'Prior file reservation outcome unknown; reconcile before retry.')
        journal.save(phase='reserving_file')
        created = client.call('POST', '/v1/buildUploadFiles', reserve_file_body(upload_id, file_name))['data']
        journal.save(file_id=identifier(created['id']), phase='file_reserved')
    file_id = identifier(journal.data['file_id'])
    files = client.call('GET', '/v1/buildUploads/' + upload_id + '/buildUploadFiles?limit=200')
    require(not files.get('links', {}).get('next'), 'Unexpected file pagination; reconcile manually.')
    require(any(item.get('id') == file_id for item in files.get('data', [])),
            'Saved file is not bound to this upload; no file writes are allowed.')
    resource = client.call('GET', '/v1/buildUploadFiles/' + file_id)['data']
    attributes = resource.get('attributes', {})
    require(attributes.get('fileSize') == len(raw) and attributes.get('assetType') == 'ASSET',
            'Reserved file metadata mismatch.')
    delivery_state = attributes.get('assetDeliveryState', {}).get('state')
    require(delivery_state != 'FAILED', 'Apple rejected the uploaded file; inspect App Store Connect.')
    if delivery_state not in ('UPLOAD_COMPLETE', 'COMPLETE') and journal.data['phase'] != 'file_committed':
        require(journal.data['phase'] != 'committing_file',
                'Commit outcome unknown; wait for Apple or reconcile before retry.')
        operations = operations_for_file(attributes.get('uploadOperations'), len(raw))
        journal.save(phase='transferring')
        for operation in operations:
            start, length = operation['offset'], operation['length']
            headers = {h['name']: h['value'] for h in operation.get('requestHeaders', [])}
            transport.request('PUT', operation['url'], headers, raw[start:start + length], api=False)
        journal.save(phase='committing_file')
        client.call('PATCH', '/v1/buildUploadFiles/' + file_id, commit_file_body(file_id))
        journal.save(phase='file_committed')
    deadline = time.monotonic() + poll_seconds
    while True:
        upload = client.call('GET', '/v1/buildUploads/' + upload_id + '?include=build')['data']
        upload_attributes = upload.get('attributes', {})
        require(upload_attributes.get('cfBundleShortVersionString') == VERSION and
                upload_attributes.get('cfBundleVersion') == BUILD and
                upload_attributes.get('platform') == 'IOS', 'Remote upload identity mismatch.')
        state = upload.get('attributes', {}).get('state', {}).get('state')
        require(state in ('AWAITING_UPLOAD', 'PROCESSING', 'FAILED', 'COMPLETE'),
                'Unknown Apple upload state; reconcile before retry.')
        # Keep Apple's errors/warnings/infos (also for a failed upload); an
        # earlier non-empty set is not erased by a later empty answer.
        notes = upload_notes(upload_attributes.get('state'))
        if notes:
            journal.save(apple_upload_notes=notes)
        require(state != 'FAILED', 'Apple build processing failed; inspect App Store Connect.')
        journal.save(apple_upload_state=state)
        linked = upload.get('relationships', {}).get('build', {}).get('data')
        if state == 'COMPLETE' and linked:
            build_id = identifier(linked['id'])
            response = client.call('GET', '/v1/builds/' + build_id + '?include=app,preReleaseVersion')
            build_resource = response['data']
            build = build_resource['attributes']
            relationships = build_resource.get('relationships', {})
            app_id = relationships.get('app', {}).get('data', {}).get('id')
            pre_id = relationships.get('preReleaseVersion', {}).get('data', {}).get('id')
            pre = next((item.get('attributes', {}) for item in response.get('included', [])
                        if item.get('type') == 'preReleaseVersions' and item.get('id') == pre_id), {})
            require(app_id == APP_ID and pre.get('version') == VERSION and pre.get('platform') == 'IOS',
                    'Processed build belongs to a different app, version, or platform.')
            require(build.get('version') == BUILD, 'Server build number does not match the candidate.')
            processing = build.get('processingState')
            require(processing not in ('FAILED', 'INVALID'),
                    'Apple rejected the processed build; inspect App Store Connect.')
            if processing == 'VALID':
                require(build.get('buildAudienceType') == EXPECTED_AUDIENCE,
                        'Server build audience does not match the selected candidate.')
                journal.save(phase='complete', build_id=build_id, build_audience=EXPECTED_AUDIENCE,
                             processing_state='VALID', app_store_uploaded=True,
                             encryption_attestation_unchanged=True, app_review_submitted=False,
                             publicly_released=False)
                return journal.data
        if time.monotonic() >= deadline:
            journal.save(phase='file_committed')
            raise UploadError('Upload is awaiting processing; rerun with the same state file to poll.')
        sleep(10)


@contextlib.contextmanager
def exclusive_state(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    lock = path.with_suffix(path.suffix + '.lock')
    descriptor = os.open(lock, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise UploadError('Another upload process holds this state lock.') from None
        yield
    finally:
        os.close(descriptor)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--candidate', choices=PROFILES, default='internal-staging-1',
                        help='Fixed verified candidate; build1 internal-only remains the default.')
    parser.add_argument('--upload', action='store_true', help='Explicitly enable Apple API writes.')
    parser.add_argument('--key', type=Path, help='Existing owner-approved App Store Connect .p8 outside Git, mode 0600.')
    parser.add_argument('--key-id')
    group = parser.add_mutually_exclusive_group()
    group.add_argument('--issuer')
    group.add_argument('--individual', action='store_true')
    parser.add_argument('--poll-seconds', type=int, default=900)
    args = parser.parse_args(argv)
    try:
        with candidate_profile(args.candidate):
            raw = validate_artifact(DEFAULT_IPA)
            if not args.upload:
                print(json.dumps({'offline_validated': True, 'candidate_profile': args.candidate,
                                  'ipa_sha256': SHA256, 'internal_only': INTERNAL_ONLY,
                                  'expected_build_audience': EXPECTED_AUDIENCE, 'app_id': APP_ID,
                                  'proposed_create_request': create_upload_body()}, indent=2))
                return 0
            require(args.key is not None and args.key_id and (args.issuer or args.individual),
                    'Upload requires an explicitly supplied existing API key and key type.')
            require(0 <= args.poll_seconds <= 3600, 'Poll duration must be 0..3600 seconds.')
            with exclusive_state(DEFAULT_STATE):
                journal = Journal(DEFAULT_STATE)
                signer = JWTSigner(args.key, args.key_id, args.issuer, args.individual)
                transport = CurlTransport()
                result = run_upload(Client(transport, signer), transport, journal, raw,
                                    DEFAULT_IPA.name, args.poll_seconds)
                print(json.dumps(result, indent=2))
        return 0
    except UploadError as error:
        print('Stopped: ' + str(error))
        return 1
    except Exception as error:
        print('Stopped safely after an unexpected error. No response payload or credential was logged; preserve the state file.')
        # Where it failed, never what it held: the exception type and the
        # function and line in this script. Messages and values stay unprinted.
        import traceback
        frames = [f for f in traceback.extract_tb(error.__traceback__)
                  if Path(f.filename).name == Path(__file__).name]
        where = ', '.join(f.name + ':' + str(f.lineno) for f in frames[-3:])
        print('Diagnostic: ' + type(error).__name__ + (' at ' + where if where else ''))
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
