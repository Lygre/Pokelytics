// Original miniatures for older items absent from the pinned item sheet.
// Draw on the same 22-pixel grid as the miniatures, with a transparent gutter
// so the compiler can trim each silhouette without clipping its dark contour.
const icon = (...layers) => '<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32" ' +
    'viewBox="-5 -5 32 32" shape-rendering="crispEdges">' + layers.join('') + '</svg>';
const fill = (color, d) => `<path fill="#${color}" d="${d}"/>`;
const outline = (color, d) => `<path d="${d}" stroke="#323034" stroke-width="2" stroke-linejoin="round"/>` + fill(color, d);

const leaf = outline('459743', 'M10 7Q11 1 20 1Q18 8 10 7Z') + fill('9be858', 'M11 6Q13 2 19 2L15 3Z');
const stem = outline('895431', 'M10 7L8 2L10 1L12 7Z') + fill('edc969', 'M9 2H10V4H9Z');
const glint = fill('fff7d9', 'M4 12Q4 8 8 8V10L6 12Z');
const plate = (rim, side, face, detail) => icon(
    outline(side, 'M5 1H21V6L17 21H1V16Z'),
    fill(rim, 'M5 1H21L17 18H1V16Z'),
    fill(face, 'M6 2H20L16 16H2Z'),
    fill('ffffff', 'M5 1H20V2H6L3 13H2Z'),
    detail,
);
const bow = (base, mid, light, pattern = '') => icon(
    outline(base, 'M9 10H13L19 19L15 18L14 21L11 14L8 21L7 18L3 19Z'),
    fill(mid, 'M9 12L5 17L8 16L8 18L10 14ZM13 12L17 17L14 16L14 18L12 14Z'),
    outline(base, 'M11 9Q1 -1 1 7V13Q1 16 11 12Q21 16 21 13V7Q21 -1 11 9Z'),
    fill(mid, 'M2 12V6Q3 3 11 10Q19 3 20 6V12L15 10L17 12L11 11L5 12L7 10Z'),
    fill(light, 'M2 10V6Q3 4 7 7H4ZM20 10V6Q19 4 15 7H18Z'),
    pattern,
    outline(mid, 'M9 8H13V13H9Z'),
    fill(light, 'M9 8H13V9H10V11H9Z'),
);

module.exports = {
    berry: icon(
        outline('aa3849', 'M11 6C0 2 -1 17 9 20H13C23 17 22 2 11 6Z'),
        fill('ee5353', 'M11 6C2 3 0 13 6 17Q16 18 18 10Q17 4 11 6Z'),
        fill('ff9580', 'M3 13Q2 5 10 6L6 13Z'), glint, stem, leaf,
    ),
    bitterberry: icon(
        outline('46823d', 'M2 19Q1 10 7 5L10 6L13 4L18 7L19 12L16 14L16 17Q10 21 2 19Z'),
        fill('94c846', 'M2 19Q1 10 7 5L10 6L13 4L18 7Q17 14 8 17L6 16Z'),
        fill('ebef70', 'M3 15L5 9L8 7L10 8L7 12ZM6 16L12 8L15 9L11 13Z'),
        fill('589536', 'M5 18L8 13L11 12L8 16ZM10 8L12 6L13 8Z'),
        outline('76b647', 'M14 6L18 1L20 2L18 7Z'),
    ),
    blackaugurite: icon(
        outline('393745', 'M2 15L4 8L11 2L15 3L20 10L19 16L14 20H7Z'),
        fill('787282', 'M4 8L11 2L15 3L9 8L8 13L2 15Z'),
        fill('cbc3c0', 'M4 8L11 2L9 6L6 7L4 11Z'),
        fill('21222e', 'M7 17L10 9L15 3L14 13ZM8 19L17 13L19 16L14 20Z'),
        fill('a2969f', 'M14 10L15 4L19 10L16 8ZM7 17L12 13L11 15Z'),
        fill('df994a', 'M11 7L13 8L12 10L10 9ZM5 12H7V14H5ZM15 14L17 16L14 17Z'),
    ),
    blankplate: plate('bfd0d1', '77858e', 'e3e9e6',
        fill('c1cbc9', 'M6 3H10L5 7ZM12 15L16 11L15 15ZM8 15L12 11L11 14Z')),
    burntberry: icon(
        outline('823d35', 'M3 11Q3 6 9 5L14 6Q20 9 19 15L20 20L14 18Q5 20 3 11Z'),
        fill('d04b2d', 'M3 11Q3 6 9 5L14 6Q20 9 18 17L14 14L8 17Z'),
        fill('fc9436', 'M4 12Q3 6 10 6L14 8L16 13L12 10L11 15L8 12L7 15Z'), glint,
        fill('623331', 'M11 18L14 15L15 18ZM17 16L19 14L20 20Z'),
        outline('a7632e', 'M11 6L4 4L4 1L10 3L14 1L13 6Z'),
    ),
    goldberry: icon(
        outline('c17c21', 'M2 11Q3 4 11 4Q20 4 20 12Q19 20 11 20Q2 20 2 11Z'),
        fill('f5bd29', 'M2 11Q3 4 11 4Q18 4 19 10Q17 17 8 18Q2 17 2 11Z'),
        fill('fff478', 'M3 12Q2 5 12 5L15 8Q13 15 4 15Z'), stem,
        fill('ffffff', 'M7 6L8 9L12 10L8 11L7 15L6 11L3 10L6 9ZM14 13H16V15H14Z'),
        fill('eb9327', 'M11 16L13 14L14 16ZM15 8H17V10H15Z'),
    ),
    iceberry: icon(
        outline('307db1', 'M2 10L7 4H14L20 9L18 16L12 21L5 18Z'),
        fill('83e4ed', 'M2 10L7 4H14L20 9L14 14L5 18Z'),
        fill('d1ffff', 'M2 10L7 4H14L11 10L5 18Z'),
        fill('549edb', 'M5 18L11 10L14 14L12 21ZM14 4L20 9H16Z'),
        fill('ffffff', 'M4 9L8 5H10L6 9ZM11 10L14 6L14 12Z'),
        outline('6396b0', 'M8 6L5 1L11 4L16 1L14 6Z'),
    ),
    legendplate: plate('f5b239', 'ad692a', 'ffe769',
        fill('995331', 'M12 2L13 7L18 9L12 11L9 16L8 11L4 9L9 7Z') +
        fill('fffcef', 'M12 4L12 8L15 9L11 10L9 14L9 10L7 9L10 8Z')),
    mintberry: icon(
        outline('207876', 'M3 14Q2 6 11 6Q19 6 19 13Q19 20 10 21Q4 20 3 14Z'),
        fill('48cab0', 'M3 14Q2 6 11 6Q19 6 18 12Q15 18 6 18Z'),
        fill('acffdc', 'M4 14Q3 8 11 8L13 12L9 17L6 17Z'), glint,
        outline('358f54', 'M11 9Q2 9 1 2Q8 1 11 6Q15 1 21 2Q19 9 11 9Z'),
        fill('98ed6f', 'M2 3Q8 2 10 8ZM12 8Q15 3 20 3Z'),
    ),
    miracleberry: icon(
        outline('9e346d', 'M3 11Q4 4 10 5L17 6Q21 12 14 17L11 21L5 17Z'),
        fill('ef5999', 'M3 11Q4 4 10 5L17 6Q19 11 12 16L8 18L5 16Z'),
        fill('ffadac', 'M4 11Q5 5 10 6L13 9L9 15L5 15Z'), glint,
        outline('63b448', 'M4 4L9 5L11 1L13 5L19 3L16 8L11 7L8 9Z'),
        fill('fff563', 'M13 8L14 11L17 12L14 13L13 17L12 13L9 12L12 11Z'),
    ),
    mysteryberry: icon(
        outline('453775', 'M3 11Q2 4 10 4Q18 3 20 14L19 18L11 20Q4 20 3 11Z'),
        fill('7463c9', 'M3 11Q2 4 10 4Q17 4 18 10L15 16L8 18Q3 16 3 11Z'),
        fill('ac92e6', 'M3 10Q3 5 10 4L13 7L9 12L4 14Z'),
        fill('fff2ab', 'M5 13V9L8 6H14L17 9V14L14 17H10L8 15V11L10 9H13V12H11V11L10 12V14L11 15H13L15 13V10L13 8H9L7 10V13Z'),
        outline('7cae62', 'M10 5L11 2L19 1L14 5Z'),
    ),
    peatblock: icon(
        outline('674238', 'M2 14L3 6L12 2L19 5L20 16L11 20L3 17Z'),
        fill('9d6643', 'M3 6L12 9L11 20L3 17Z'),
        fill('cd995d', 'M3 6L12 2L19 5L12 10L5 9Z'),
        fill('f1c47c', 'M3 6L12 2L15 3L7 7ZM4 10L7 11L4 13Z'),
        fill('62392d', 'M4 14L9 16L10 19L8 17L5 17ZM8 8L10 10L8 13Z'),
        fill('ba804e', 'M13 12L17 9L19 11L15 12L13 16ZM16 16L18 14L19 16Z'),
        fill('758345', 'M6 6L11 4L14 6L12 8L10 7Z'),
    ),
    pinkbow: bow('bb3867', 'fb79ac', 'ffd5de'),
    polkadotbow: bow('494093', '6f84db', 'c7ddfe',
        fill('fff5d8', 'M3 8H5V10H3ZM6 11H8V13H6ZM17 8H19V10H17ZM14 11H16V13H14Z')),
    przcureberry: icon(
        outline('ab6030', 'M4 12L8 4L12 3L18 6L20 12L15 19L10 20L4 17Z'),
        fill('ffa836', 'M4 12L8 4L12 3L18 6L19 11L14 16L8 18L4 16Z'),
        fill('ffe468', 'M4 12L8 4L12 3L17 6L13 11L6 15Z'),
        fill('a54d32', 'M16 5L12 10H17L8 19L11 13H6L12 6Z'),
        outline('8abc4b', 'M7 6L2 3L8 3L13 1L11 6Z'),
        fill('fffde6', 'M6 11L7 7L9 8Z'),
    ),
    psncureberry: icon(
        outline('774990', 'M6 12C0 11 2 3 9 4L13 5C20 3 23 13 16 14Q15 21 10 20Q5 19 6 12Z'),
        fill('c379c4', 'M6 11C1 11 3 4 8 4L13 5Q19 4 19 11L15 13L11 9ZM6 14L10 11L15 13Q13 19 7 17Z'),
        fill('ffe2ef', 'M4 9V6H7V8ZM8 16V13H11V15ZM14 10V7H17V9Z'),
        outline('5caa58', 'M10 6Q6 6 5 2L11 3L16 1Q16 6 10 6Z'),
        fill('ace666', 'M6 3L11 4L15 2L12 5H9Z'),
    ),
};
